#!/usr/bin/env python3
# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

"""Compile schema-v1 JSON into a static lm_spi_sequencer program."""

import argparse
import errno
import json
import os
import re
import secrets
import sys
from collections.abc import Sequence
from dataclasses import dataclass, replace
from enum import Enum, auto
from fractions import Fraction
from pathlib import Path
from stat import S_IMODE, S_ISLNK, S_ISREG

MAX_INPUT_BYTES = 1024 * 1024
MAX_MS = 65535
MAX_INSTRUCTIONS = 256
MAX_DEVICES = 256
MAX_FRAME_BITS = 128
MAX_TIMING = 2_147_483_647
BASIC_NAME = re.compile(r"[a-z][a-z0-9]*(?:_[a-z0-9]+)*")
HEX = re.compile(r"0[xX][0-9a-fA-F]+")
BINARY = re.compile(r"0[bB][01]+")
VHDL_KEYWORDS = frozenset("""
    abs access after alias all and architecture array assert attribute begin
    block body buffer bus case component configuration constant disconnect
    downto else elsif end entity exit file for function generate generic group
    guarded if impure in inertial inout is label library linkage literal loop
    map mod nand new next nor not null of on open or others out package port
    postponed procedure process pure range record register reject rem report
    return rol ror select severity signal shared sla sll sra srl subtype then
    to transport type unaffected units until use variable wait when while with
    xnor xor
""".split())
# Design units in this repository. A generated package must not replace any of them.
PROJECT_UNITS = frozenset("""
    lm_spi_master lm_spi_slave lm_spi_sequencer lm_spi_master_pkg lm_spi_seq_pkg
    example_sequencer example_program_pkg generated_config_top spi_seq_register_model
    lm_spi_master_synth lm_spi_sequencer_synth tb_lm_spi_generated tb_lm_spi_sequencer
    tb_lm_spi_master tb_lm_spi_master_frequency tb_lm_spi_master_inactive
    tb_lm_spi_master_invalid tb_lm_spi_master_slave tb_lm_spi_slave tb_lm_spi_slave_invalid
    tb_lm_spi_seq_bus tb_lm_spi_seq_invalid tb_lm_spi_seq_slave tb_lm_spi_seq_timer
    tb_lm_spi_generated_equivalence tb_lm_spi_generated_frames tb_lm_spi_generated_timeout
""".split())
PROTOCOL = "spi"
RENAMED_PROFILE_FIELDS = {
    "address_byte_order": "register_address_byte_order",
    "data_byte_order": "register_data_byte_order",
}
# Stable inspection labels for instructions that have no JSON operation.
SOURCE_CONFIG_DONE = "(end of configuration)"
SOURCE_END_PROGRAM = "(end of program)"


class ConfigError(Exception):
    """Expected input or output error, with a diagnostic category and path."""

    def __init__(self, category: str, path: str, message: str):
        self.category = category
        self.path = path
        # Secondary problems, such as temporary-file cleanup, reported after the error.
        self.warnings: tuple[str, ...] = ()
        super().__init__(f"{category}: {path}: {message}")


def field_path(parent: str, key: str) -> str:
    if re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_]*", key):
        return f"{parent}.{key}" if parent != "$" else key
    return f"{parent}[{ascii(key)}]"


@dataclass(frozen=True)
class ObjectPairs:
    pairs: list[tuple[str, object]]


@dataclass(frozen=True)
class InvalidToken:
    message: str


def parse_integer(token: str) -> int | InvalidToken:
    # Keep the same limit on Python versions with and without int's digit cap.
    if len(token.lstrip("-")) > 1024:
        return InvalidToken("integer literals may contain at most 1024 digits")
    return int(token)


def unpack_json(value: object, path: str = "$") -> object:
    if isinstance(value, ObjectPairs):
        result = {}
        for key, child in value.pairs:
            location = field_path(path, key)
            if key in result:
                raise ConfigError("JSON error", location, "duplicate object key")
            result[key] = unpack_json(child, location)
        return result
    if isinstance(value, list):
        return [unpack_json(child, f"{path}[{index}]") for index, child in enumerate(value)]
    if isinstance(value, InvalidToken):
        raise ConfigError("JSON error", path, value.message)
    return value


def parse_json(raw: bytes) -> object:
    if len(raw) > MAX_INPUT_BYTES:
        raise ConfigError("JSON error", "$", "input exceeds 1 MiB")
    if raw.startswith(b"\xef\xbb\xbf"):
        raise ConfigError("JSON error", "$", "use UTF-8 without a BOM")
    try:
        source = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ConfigError("JSON error", "$", f"invalid UTF-8 at byte offset {error.start}") from None
    try:
        parsed = json.loads(
            source,
            object_pairs_hook=ObjectPairs,
            parse_int=parse_integer,
            parse_constant=lambda token: InvalidToken(f"nonstandard JSON constant {token}"),
        )
        return unpack_json(parsed)
    except json.JSONDecodeError as error:
        raise ConfigError("JSON error", "$", f"line {error.lineno}, column {error.colno}: {error.msg}") from None
    except RecursionError:
        raise ConfigError("JSON error", "$", "JSON nesting is too deep") from None


def load_program(path: Path) -> "Program":
    flags = os.O_RDONLY | getattr(os, "O_NONBLOCK", 0) | getattr(os, "O_BINARY", 0)
    try:
        descriptor = os.open(path, flags)
        try:
            if not S_ISREG(os.fstat(descriptor).st_mode):
                raise ConfigError("input file error", ascii(path.name), "input must be a regular file")
            with open(descriptor, "rb", closefd=False) as source:
                raw = source.read(MAX_INPUT_BYTES + 1)
        finally:
            os.close(descriptor)
    except OSError as error:
        raise ConfigError("input file error", ascii(path.name), error.strerror or "unable to read") from None
    return normalize(parse_json(raw))


def object_at(value: object, path: str) -> dict[str, object]:
    if not isinstance(value, dict):
        raise ConfigError("structural error", path, "expected an object")
    return value


def require_fields(
    fields: dict[str, object], path: str, required: tuple[str, ...], optional: tuple[str, ...] = ()
) -> None:
    for key in required:
        if key not in fields:
            raise ConfigError("structural error", field_path(path, key), "required field is missing")
    for key in sorted(fields):
        if key not in required and key not in optional:
            raise ConfigError("structural error", field_path(path, key), "unexpected field")


def array_at(value: object, path: str) -> list:
    if not isinstance(value, list):
        raise ConfigError("structural error", path, "expected an array")
    return value


def string_at(value: object, path: str) -> str:
    if not isinstance(value, str) or not value:
        raise ConfigError("structural error", path, "expected a nonempty string")
    return value


def integer_at(value: object, path: str) -> int:
    if type(value) is not int:
        raise ConfigError("structural error", path, "expected a JSON integer")
    return value


def unsigned(value: object, path: str) -> int:
    if type(value) is int:
        if value < 0:
            raise ConfigError("semantic error", path, "expected an unsigned value")
        return value
    if isinstance(value, str) and HEX.fullmatch(value):
        return int(value, 16)
    raise ConfigError("structural error", path, "expected a JSON integer or 0x-prefixed hexadecimal string")


def bounded_int(value: object, path: str, minimum: int, maximum: int) -> int:
    number = integer_at(value, path)
    if not minimum <= number <= maximum:
        raise ConfigError("semantic error", path, f"expected {minimum} through {maximum}")
    return number


class Opcode(Enum):
    op_write = auto()
    op_read = auto()
    op_verify = auto()
    op_delay = auto()
    op_wait_until = auto()
    op_config_done = auto()
    op_loop_begin = auto()
    op_loop_end = auto()
    op_end_program = auto()


class Order(Enum):
    msb_first = auto()
    lsb_first = auto()


class RxOrder(Enum):
    rx_field_msb_first = auto()
    rx_field_lsb_first = auto()
    rx_little_endian_bytes_msb_first = auto()
    rx_big_endian_bytes_lsb_first = auto()


@dataclass(frozen=True)
class PhysicalProfile:
    alias: str
    chip_select: int
    spi_freq_hz: int
    spi_mode: int
    msb_first: bool
    ssel_active_level: int
    cs_setup_ns: int
    cs_hold_ns: int
    cs_inactive_ns: int
    half_period: int
    setup_cycles: int
    hold_cycles: int
    inactive_cycles: int


@dataclass(frozen=True)
class RxField:
    offset: int
    bits: int
    order: RxOrder


@dataclass(frozen=True)
class Instruction:
    opcode: Opcode
    device: int = 0
    reg_addr: int = 0
    tx_frame: int = 0
    frame_bits: int = 0
    rx: RxField | None = None
    value: int = 0
    mask: int = 0
    delay_ms: int = 0
    poll_ms: int = 0
    timeout_ms: int = 0
    result_id: int = 0
    loop_ms: int = 0
    # Inspection metadata, ignored by the VHDL emitter.
    source: str = ""


@dataclass(frozen=True)
class Program:
    schema_version: int
    protocol: str
    name: str
    clk_freq_hz: int
    frame_capacity: int
    devices: tuple[PhysicalProfile, ...]
    instructions: tuple[Instruction, ...]

    @property
    def package_name(self) -> str:
        return f"{self.name}_pkg"

    @property
    def periodic(self) -> bool:
        return self.instructions[-1].opcode is Opcode.op_loop_end


@dataclass(frozen=True)
class LogicalField:
    width: int
    bit_order: Order
    byte_order: Order

    def encode(self, value: int) -> str:
        bits = f"{value:0{self.width}b}"
        if self.width <= 8 or self.width % 8:
            return bits if self.bit_order is Order.msb_first else bits[::-1]
        octets = [bits[index:index + 8] for index in range(0, self.width, 8)]
        if self.byte_order is Order.lsb_first:
            octets.reverse()
        if self.bit_order is Order.lsb_first:
            octets = [octet[::-1] for octet in octets]
        return "".join(octets)

    def rx_field(self, offset: int) -> RxField:
        bit_order = self.bit_order
        byte_order = self.byte_order if self.width > 8 and self.width % 8 == 0 else bit_order
        orders = {
            (Order.msb_first, Order.msb_first): RxOrder.rx_field_msb_first,
            (Order.lsb_first, Order.lsb_first): RxOrder.rx_field_lsb_first,
            (Order.lsb_first, Order.msb_first): RxOrder.rx_little_endian_bytes_msb_first,
            (Order.msb_first, Order.lsb_first): RxOrder.rx_big_endian_bytes_lsb_first,
        }
        return RxField(offset, self.width, orders[byte_order, bit_order])


@dataclass(frozen=True)
class FieldSlice:
    field: str
    offset: int
    width: int


@dataclass(frozen=True)
class Template:
    segments: tuple[str | FieldSlice, ...]
    frame_bits: int
    rx: RxField | None


@dataclass(frozen=True)
class AccessFormat:
    data: LogicalField
    read: Template | None
    write: Template | None


@dataclass(frozen=True)
class Group:
    first: int
    last: int
    access: AccessFormat


@dataclass(frozen=True)
class Device:
    physical: PhysicalProfile
    address: LogicalField
    default: AccessFormat | None
    groups: tuple[Group, ...]

    def resolve(self, register: int, path: str) -> AccessFormat:
        for group in self.groups:
            if group.first <= register <= group.last:
                return group.access
        if self.default is None:
            raise ConfigError("semantic error", path, "register is outside all declared groups and has no default format")
        return self.default


def ceil_div(numerator: int, denominator: int) -> int:
    return (numerator + denominator - 1) // denominator


def attempt_cycles(profile: PhysicalProfile, frame_bits: int) -> int:
    """Return the shortest WAIT_UNTIL deadline that one attempt can meet, in system-clock cycles."""
    response = profile.setup_cycles + (2 * frame_bits - 1) * profile.half_period + profile.hold_cycles + 2
    # Command acceptance and response consumption take one cycle each. The deadline wins a tie.
    return response + 3


def check_timeout(instruction: Instruction, profile: PhysicalProfile, clock: int) -> None:
    cycles = attempt_cycles(profile, instruction.frame_bits)
    # The sequencer rounds the timeout up to system-clock cycles.
    minimum = (cycles - 1) * 1000 // clock + 1
    if instruction.timeout_ms < minimum:
        limit = f", above the supported maximum of {MAX_MS} ms" if minimum > MAX_MS else ""
        raise ConfigError("semantic error", f"{instruction.source}.timeout_ms",
                          f"requested {instruction.timeout_ms} ms, but one {instruction.frame_bits}-bit attempt "
                          f"requires at least {minimum} ms ({cycles} system-clock cycles){limit}")


def physical_profile(alias: str, profile: dict[str, object], path: str, clock: int) -> PhysicalProfile:
    index = bounded_int(profile["chip_select"], f"{path}.chip_select", 0, MAX_DEVICES - 1)
    frequency = bounded_int(profile["spi_freq_hz"], f"{path}.spi_freq_hz", 1, MAX_TIMING)
    if frequency > clock // 2:
        raise ConfigError("semantic error", f"{path}.spi_freq_hz",
                          f"requested SCK exceeds floor(clk_freq_hz / 2) = {clock // 2} Hz")
    mode = bounded_int(profile.get("spi_mode", 0), f"{path}.spi_mode", 0, 3)
    msb_first = profile.get("msb_first", True)
    if type(msb_first) is not bool:
        raise ConfigError("structural error", f"{path}.msb_first", "expected a JSON boolean")
    polarity = bounded_int(profile.get("ssel_active_level", 0), f"{path}.ssel_active_level", 0, 1)
    timing = []
    cycles = []
    for field in ("cs_setup_ns", "cs_hold_ns", "cs_inactive_ns"):
        location = f"{path}.{field}"
        ns = bounded_int(profile.get(field, 0), location, 0, MAX_TIMING)
        rounded = ceil_div(clock * ns, 1_000_000_000)
        if rounded > MAX_TIMING:
            raise ConfigError("semantic error", location, f"rounded timing exceeds {MAX_TIMING} system-clock cycles")
        timing.append(ns)
        cycles.append(rounded)
    return PhysicalProfile(
        alias, index, frequency, mode, msb_first, polarity, *timing,
        ceil_div(clock, 2 * frequency), max(1, cycles[0]), max(1, cycles[1]), cycles[2],
    )


def order_at(value: object, path: str) -> Order:
    order = string_at(value, path)
    if order not in Order.__members__:
        raise ConfigError("semantic error", path, "expected msb_first or lsb_first")
    return Order[order]


def logical_field(profile: dict[str, object], path: str, kind: str) -> LogicalField:
    stem = f"register_{kind}_"
    width = bounded_int(profile[stem + "bits"], f"{path}.{stem}bits", 1, 32)
    bit_order = order_at(profile.get(stem + "bit_order", "msb_first"), f"{path}.{stem}bit_order")
    key = stem + "byte_order"
    byte_path = f"{path}.{key}"
    if key in profile:
        byte_order = order_at(profile[key], byte_path)
        if width % 8:
            raise ConfigError("semantic error", byte_path, "byte order requires a whole-byte field")
    elif width > 8 and width % 8 == 0:
        raise ConfigError("structural error", byte_path, f"required for a {width}-bit field")
    else:
        byte_order = Order.msb_first
    return LogicalField(width, bit_order, byte_order if width > 8 else Order.msb_first)


def word(value: object, path: str, width: int, kind: str) -> int:
    number = unsigned(value, path)
    if number >= 1 << width:
        shown = f"0x{number:X}" if number.bit_length() <= 32 else "value"
        raise ConfigError("semantic error", path, f"{shown} exceeds {width}-bit {kind} width")
    return number


def comparison_mask(value: object, path: str, width: int) -> int:
    mask = word(value, path, width, "data")
    if mask == 0:
        raise ConfigError("semantic error", path, "comparison mask must be nonzero")
    return mask


def constant_bits(value: object, width: int, path: str) -> str:
    if isinstance(value, str) and BINARY.fullmatch(value):
        number = int(value, 2)
    else:
        try:
            number = unsigned(value, path)
        except ConfigError as error:
            if error.category == "structural error":
                raise ConfigError("structural error", path,
                                  "expected a JSON integer or 0x- or 0b-prefixed string") from None
            raise
    if number.bit_length() > width:
        raise ConfigError("semantic error", path, f"constant exceeds {width}-bit segment width")
    return f"{number:0{width}b}"


def resolve_template(value: object, path: str, address: LogicalField, data: LogicalField,
                     read: bool, fixed: bool) -> Template:
    template = object_at(value, path)
    require_fields(template, path, ("tx", "rx") if read else ("tx",))
    tx_path = f"{path}.tx"
    tx = array_at(template["tx"], tx_path)
    if not tx:
        raise ConfigError("semantic error", tx_path, "expected a nonempty TX template")

    widths = {"address": address.width}
    if not read:
        widths["value"] = data.width
    covered = dict.fromkeys(widths, 0)
    segments = []
    total = 0
    for index, value in enumerate(tx):
        location = f"{tx_path}[{index}]"
        segment = object_at(value, location)
        if "field" in segment:
            partial = "offset_bits" in segment or "bits" in segment
            require_fields(segment, location, ("field", "offset_bits", "bits") if partial else ("field",))
            field = string_at(segment["field"], f"{location}.field")
            if field not in widths:
                raise ConfigError("semantic error", f"{location}.field", f"unsupported TX field {ascii(field)}")
            width = widths[field]
            offset = 0
            if partial:
                offset = bounded_int(segment["offset_bits"], f"{location}.offset_bits", 0, width - 1)
                width = bounded_int(segment["bits"], f"{location}.bits", 1, width - offset)
            bits = ((1 << width) - 1) << offset
            if covered[field] & bits:
                raise ConfigError("semantic error", location, f"overlapping {field} bits in TX template")
            covered[field] |= bits
            segments.append(FieldSlice(field, offset, width))
        else:
            require_fields(segment, location, ("constant", "bits"))
            width = bounded_int(segment["bits"], f"{location}.bits", 1, MAX_FRAME_BITS)
            segments.append(constant_bits(segment["constant"], width, f"{location}.constant"))
        total += width
        if total > MAX_FRAME_BITS:
            raise ConfigError("semantic error", tx_path, f"TX frame exceeds {MAX_FRAME_BITS} bits")

    for field, width in widths.items():
        if field == "address" and fixed and covered[field] == 0:
            continue
        if covered[field] != (1 << width) - 1:
            raise ConfigError("semantic error", tx_path, f"TX segments must cover every {field} bit exactly once")

    rx_field = None
    if read:
        rx_path = f"{path}.rx"
        rx = object_at(template["rx"], rx_path)
        require_fields(rx, rx_path, ("offset_bits",))
        offset = bounded_int(rx["offset_bits"], f"{rx_path}.offset_bits", 0, MAX_FRAME_BITS)
        if offset + data.width > total:
            raise ConfigError("semantic error", f"{rx_path}.offset_bits", "RX field extends outside the TX frame")
        rx_field = data.rx_field(offset)
    return Template(tuple(segments), total, rx_field)


def check_renamed_fields(fields: dict[str, object], path: str) -> None:
    for old, new in RENAMED_PROFILE_FIELDS.items():
        if old in fields:
            raise ConfigError("structural error", field_path(path, old), f"field was renamed to {new}")


def resolve_access(profile: dict[str, object], path: str, address: LogicalField, fixed: bool) -> AccessFormat:
    data = logical_field(profile, path, "data")
    access_path = f"{path}.access"
    access = object_at(profile["access"], access_path)
    require_fields(access, access_path, (), ("read", "write"))
    if not access:
        raise ConfigError("semantic error", access_path, "expected at least one of read or write")
    read = resolve_template(access["read"], f"{access_path}.read", address, data, True, fixed) if "read" in access else None
    write = resolve_template(access["write"], f"{access_path}.write", address, data, False, fixed) if "write" in access else None
    return AccessFormat(data, read, write)


DATA_FIELDS = ("register_data_bits", "register_data_bit_order", "register_data_byte_order")
PHYSICAL_DEFAULTS = ("spi_mode", "msb_first", "ssel_active_level", "cs_setup_ns", "cs_hold_ns", "cs_inactive_ns")


def resolve_groups(value: object, path: str, address: LogicalField) -> tuple[Group, ...]:
    groups = []
    for index, value in enumerate(array_at(value, path)):
        location = f"{path}[{index}]"
        group = object_at(value, location)
        check_renamed_fields(group, location)
        require_fields(group, location, ("first_register", "last_register", DATA_FIELDS[0], "access"), DATA_FIELDS[1:])
        first = word(group["first_register"], f"{location}.first_register", address.width, "register address")
        last = word(group["last_register"], f"{location}.last_register", address.width, "register address")
        if first > last:
            raise ConfigError("semantic error", f"{location}.first_register", "first register exceeds last register")
        groups.append((Group(first, last, resolve_access(group, location, address, first == last)), location))
    groups.sort(key=lambda item: item[0].first)
    for (previous, previous_path), (current, current_path) in zip(groups, groups[1:]):
        if current.first <= previous.last:
            raise ConfigError("semantic error", f"{current_path}.first_register", f"range overlaps {previous_path}")
    return tuple(group for group, _ in groups)


def resolve_devices(value: object, clock: int) -> dict[str, Device]:
    profiles = object_at(value, "devices")
    if not 1 <= len(profiles) <= MAX_DEVICES:
        raise ConfigError("semantic error", "devices", f"expected 1 through {MAX_DEVICES} device profiles")
    devices = {}
    indices = set()
    for alias in sorted(profiles):
        path = field_path("devices", alias)
        string_at(alias, path)
        profile = object_at(profiles[alias], path)
        check_renamed_fields(profile, path)
        default = "access" in profile
        require_fields(
            profile, path,
            ("chip_select", "spi_freq_hz", "register_address_bits") + ((DATA_FIELDS[0], "access") if default else ()),
            PHYSICAL_DEFAULTS + ("register_address_bit_order", "register_address_byte_order", "register_groups")
            + (DATA_FIELDS[1:] if default else ()),
        )
        physical = physical_profile(alias, profile, path, clock)
        if physical.chip_select in indices:
            raise ConfigError("semantic error", f"{path}.chip_select", "duplicate chip-select index")
        indices.add(physical.chip_select)
        address = logical_field(profile, path, "address")
        groups = resolve_groups(profile.get("register_groups", []), f"{path}.register_groups", address)
        access = resolve_access(profile, path, address, False) if default else None
        if access is None and not groups:
            raise ConfigError("semantic error", path, "expected default access or at least one register group")
        devices[alias] = Device(physical, address, access, groups)

    if indices != set(range(len(profiles))):
        raise ConfigError("semantic error", "devices", f"chip-select indices must be contiguous from 0 to {len(profiles) - 1}")
    return dict(sorted(devices.items(), key=lambda item: item[1].physical.chip_select))


REGISTER_FIELDS = ("op", "device", "register")
OP_FIELDS = {
    "write": REGISTER_FIELDS + ("value",),
    "read": REGISTER_FIELDS + ("id",),
    "verify": REGISTER_FIELDS + ("expected", "mask"),
    "delay": ("op", "delay_ms"),
    "wait_until": REGISTER_FIELDS + ("expected", "mask", "poll_interval_ms", "timeout_ms"),
}
REGISTER_OPCODES = frozenset(Opcode[f"op_{name}"] for name in OP_FIELDS if name != "delay")


def compile_transfer(instruction: Instruction, device: Device, access: AccessFormat, data: int = 0) -> Instruction:
    write = instruction.opcode is Opcode.op_write
    template = access.write if write else access.read
    if template is None:
        direction = "write" if write else "read"
        raise ConfigError("semantic error", instruction.source, f"resolved format does not support {direction} access")
    fields = {"address": device.address.encode(instruction.reg_addr)}
    if write:
        fields["value"] = access.data.encode(data)
    frame = "".join(
        segment if isinstance(segment, str) else fields[segment.field][segment.offset:segment.offset + segment.width]
        for segment in template.segments
    )
    return replace(instruction, tx_frame=int(frame, 2), frame_bits=template.frame_bits, rx=template.rx)


def expand_operation(
    value: object, path: str, devices: dict[str, Device], clock: int, monitoring: bool
) -> tuple[Instruction, ...]:
    operation = object_at(value, path)
    if "op" not in operation:
        raise ConfigError("structural error", f"{path}.op", "required field is missing")
    name = string_at(operation["op"], f"{path}.op")
    if name not in OP_FIELDS:
        raise ConfigError("semantic error", f"{path}.op", f"unsupported operation {ascii(name)}")
    require_fields(operation, path, OP_FIELDS[name], ("verify",) if name == "write" else ())
    opcode = Opcode[f"op_{name}"]
    if opcode is Opcode.op_delay:
        if monitoring:
            raise ConfigError("semantic error", f"{path}.op", "delay is not supported in monitoring")
        delay = bounded_int(operation["delay_ms"], f"{path}.delay_ms", 0, MAX_MS)
        return (Instruction(opcode, delay_ms=delay, source=path),)

    alias = string_at(operation["device"], f"{path}.device")
    if alias not in devices:
        raise ConfigError("semantic error", f"{path}.device", f"unknown device {ascii(alias)}")
    device = devices[alias]
    register = word(operation["register"], f"{path}.register", device.address.width, "register address")
    access = device.resolve(register, f"{path}.register")
    instruction = Instruction(opcode, device=device.physical.chip_select, reg_addr=register, source=path)
    width = access.data.width
    if opcode is Opcode.op_write:
        data = word(operation["value"], f"{path}.value", width, "data")
        written = compile_transfer(instruction, device, access, data)
        verify = operation.get("verify", False)
        if verify is False:
            return (written,)
        verify_path = f"{path}.verify"
        if verify is True:
            mask = (1 << width) - 1
        else:
            verify_object = object_at(verify, verify_path)
            require_fields(verify_object, verify_path, ("mask",))
            mask = comparison_mask(verify_object["mask"], f"{verify_path}.mask", width)
        verified = replace(instruction, opcode=Opcode.op_verify, value=data, mask=mask, source=verify_path)
        return written, compile_transfer(verified, device, access)

    if opcode is Opcode.op_read:
        result_id = bounded_int(operation["id"], f"{path}.id", 0, 255)
        instruction = replace(instruction, result_id=result_id)
    else:
        expected = word(operation["expected"], f"{path}.expected", width, "data")
        mask = comparison_mask(operation["mask"], f"{path}.mask", width)
        instruction = replace(instruction, value=expected, mask=mask)
    if opcode is Opcode.op_wait_until:
        poll = bounded_int(operation["poll_interval_ms"], f"{path}.poll_interval_ms", 1, MAX_MS)
        timeout = bounded_int(operation["timeout_ms"], f"{path}.timeout_ms", 1, MAX_MS)
        instruction = replace(instruction, poll_ms=poll, timeout_ms=timeout)
    compiled = compile_transfer(instruction, device, access)
    if opcode is Opcode.op_wait_until:
        check_timeout(compiled, device.physical, clock)
    return (compiled,)


def expand_operations(
    operations: list, path: str, devices: dict[str, Device], clock: int, monitoring: bool = False
) -> list[Instruction]:
    return [
        instruction
        for index, operation in enumerate(operations)
        for instruction in expand_operation(operation, f"{path}[{index}]", devices, clock, monitoring)
    ]


def normalize(value: object) -> Program:
    root = object_at(value, "$")
    require_fields(root, "$", ("schema_version", "protocol", "name", "clk_freq_hz", "devices", "configuration"),
                   ("startup_delay_ms", "monitoring"))
    version = integer_at(root["schema_version"], "schema_version")
    if version != 1:
        raise ConfigError("semantic error", "schema_version", "unsupported version, expected 1")
    protocol = string_at(root["protocol"], "protocol")
    if protocol != PROTOCOL:
        raise ConfigError("semantic error", "protocol",
                          f"unsupported protocol {ascii(protocol)}, this generator accepts only 'spi'")
    name = string_at(root["name"], "name")
    if not BASIC_NAME.fullmatch(name):
        raise ConfigError("semantic error", "name", "expected a lowercase VHDL-93 basic identifier")
    # Only the emitted package identifier appears in VHDL, so check that identifier.
    package = f"{name}_pkg"
    if package in VHDL_KEYWORDS:
        raise ConfigError("semantic error", "name", f"generated package name {package} is a VHDL reserved word")
    if package in PROJECT_UNITS:
        raise ConfigError("semantic error", "name", f"generated package {package} collides with a project design unit")

    clock = bounded_int(root["clk_freq_hz"], "clk_freq_hz", 1, MAX_TIMING)
    devices = resolve_devices(root["devices"], clock)
    startup = bounded_int(root.get("startup_delay_ms", 0), "startup_delay_ms", 0, MAX_MS)
    configuration = array_at(root["configuration"], "configuration")
    instructions = []
    if startup > 0:
        instructions.append(Instruction(Opcode.op_delay, delay_ms=startup, source="startup_delay_ms"))
    instructions.extend(expand_operations(configuration, "configuration", devices, clock))
    instructions.append(Instruction(Opcode.op_config_done, source=SOURCE_CONFIG_DONE))
    monitoring_operations = []
    if "monitoring" in root:
        monitoring = object_at(root["monitoring"], "monitoring")
        require_fields(monitoring, "monitoring", ("interval_ms", "operations"))
        interval = bounded_int(monitoring["interval_ms"], "monitoring.interval_ms", 1, MAX_MS)
        monitoring_operations = array_at(monitoring["operations"], "monitoring.operations")
        if not monitoring_operations:
            raise ConfigError("semantic error", "monitoring.operations", "expected at least one operation")
        instructions.append(Instruction(Opcode.op_loop_begin, source="monitoring"))
        instructions.extend(
            expand_operations(monitoring_operations, "monitoring.operations", devices, clock, monitoring=True))
        instructions.append(Instruction(Opcode.op_loop_end, loop_ms=interval, source="monitoring.interval_ms"))
    else:
        instructions.append(Instruction(Opcode.op_end_program, source=SOURCE_END_PROGRAM))

    count = len(instructions)
    if count > MAX_INSTRUCTIONS:
        operations = len(configuration) + len(monitoring_operations)
        structural = 3 if monitoring_operations else 2
        automatic_verifies = count - operations - structural - bool(startup)
        raise ConfigError(
            "semantic error", "program", f"expanded instruction count {count} exceeds maximum {MAX_INSTRUCTIONS} "
            f"({operations} operations, {automatic_verifies} automatic verifies, "
            f"{int(bool(startup))} startup delay, {structural} structural instructions)",
        )
    profiles = tuple(device.physical for device in devices.values())
    capacity = max(1, max(instruction.frame_bits for instruction in instructions))
    return Program(version, protocol, name, clock, capacity, profiles, tuple(instructions))


VHDL_OPERANDS = {
    Opcode.op_write: (),
    Opcode.op_read: ("result_id",),
    Opcode.op_verify: ("value", "mask"),
    Opcode.op_delay: ("delay_ms",),
    Opcode.op_wait_until: ("value", "mask", "poll_ms", "timeout_ms"),
    Opcode.op_config_done: (),
    Opcode.op_loop_begin: (),
    Opcode.op_loop_end: ("loop_ms",),
    Opcode.op_end_program: (),
}


def frame_digits(instruction: Instruction) -> tuple[str, str]:
    bits = instruction.frame_bits
    if bits % 4 == 0:
        return "x", f"{instruction.tx_frame:0{bits // 4}X}"
    return "b", f"{instruction.tx_frame:0{bits}b}"


def vhdl_device(device: PhysicalProfile) -> tuple[tuple[str, str], ...]:
    return (
        ("spi_freq_hz", str(device.spi_freq_hz)),
        ("cpol", f"'{device.spi_mode // 2}'"),
        ("cpha", f"'{device.spi_mode % 2}'"),
        ("msb_first", "true" if device.msb_first else "false"),
        ("ssel_active_level", f"'{device.ssel_active_level}'"),
        ("cs_setup_ns", str(device.cs_setup_ns)),
        ("cs_hold_ns", str(device.cs_hold_ns)),
        ("cs_inactive_ns", str(device.cs_inactive_ns)),
    )


def vhdl_instruction(instruction: Instruction) -> list[tuple[str, str]]:
    opcode = instruction.opcode
    args = [("opcode", opcode.name)]
    if opcode in REGISTER_OPCODES:
        kind, digits = frame_digits(instruction)
        prefix = "x" if kind == "x" else ""
        args.extend((
            ("device", str(instruction.device)),
            ("reg_addr", f'x"{instruction.reg_addr:08X}"'),
            ("tx_frame", f'f_frame({prefix}"{digits}")'),
            ("frame_bits", str(instruction.frame_bits)),
        ))
    if instruction.rx is not None:
        args.extend((
            ("rx_offset", str(instruction.rx.offset)),
            ("rx_bits", str(instruction.rx.bits)),
            ("rx_order", instruction.rx.order.name),
        ))
    for operand in VHDL_OPERANDS[opcode]:
        number = getattr(instruction, operand)
        args.append((operand, f'x"{number:08X}"' if operand in ("value", "mask") else str(number)))
    return args


def vhdl_association(index: int, constructor: str, args: Sequence[tuple[str, str]]) -> str:
    width = max(len(field) for field, _ in args)
    operands = ",\n".join(f"      {field:<{width}} => {value}" for field, value in args)
    return f"    {index} => {constructor}(\n{operands}\n    )"


def emit_vhdl(program: Program) -> str:
    package = program.package_name
    devices = ",\n".join(vhdl_association(profile.chip_select, "f_device_config", vhdl_device(profile))
                        for profile in program.devices)
    instructions = ",\n".join(vhdl_association(pc, "f_instruction", vhdl_instruction(instruction))
                             for pc, instruction in enumerate(program.instructions))
    return "\n".join((
        "--=============================================================================",
        f"-- Module Name : {package}",
        f"-- Static program for lm_spi_seq_pkg (JSON schema {program.schema_version}).",
        "--=============================================================================",
        "",
        "library ieee;",
        "use ieee.std_logic_1164.all;",
        "",
        "use work.lm_spi_master_pkg.all;",
        "use work.lm_spi_seq_pkg.all;",
        "",
        f"package {package} is",
        f"  constant C_CLK_FREQ_HZ : positive := {program.clk_freq_hz};",
        f"  constant C_FRAME_BITS  : positive := {program.frame_capacity};",
        f"  constant C_DEVICES     : t_spi_device_array(0 to {len(program.devices) - 1}) := (",
        devices,
        "  );",
        f"  constant C_PROGRAM     : t_spi_program(0 to {len(program.instructions) - 1}) := (",
        instructions,
        "  );",
        f"end package {package};",
        "",
    ))


def summary(program: Program) -> str:
    mode = "periodic" if program.periodic else "finite"
    count = len(program.devices)
    return (f"Valid schema v{program.schema_version} {program.protocol.upper()} program "
            f"{program.name} ({program.package_name}), {count} device{'' if count == 1 else 's'}, "
            f"{len(program.instructions)} instructions, {mode}, frame capacity {program.frame_capacity} bits")


def inspect_device(profile: PhysicalProfile, clock: int) -> tuple[str, ...]:
    effective = str(Fraction(clock, 2 * profile.half_period))
    return (
        str(profile.chip_select), ascii(profile.alias), str(profile.spi_mode),
        "msb_first" if profile.msb_first else "lsb_first", str(profile.ssel_active_level),
        str(profile.spi_freq_hz), effective, str(profile.half_period),
        str(profile.cs_setup_ns), str(profile.cs_hold_ns), str(profile.cs_inactive_ns),
        str(profile.setup_cycles), str(profile.hold_cycles), str(profile.inactive_cycles),
    )


def inspect_instruction(instruction: Instruction, devices: tuple[PhysicalProfile, ...]) -> str:
    opcode = instruction.opcode
    parts = [opcode.name.removeprefix("op_").upper()]
    if opcode in REGISTER_OPCODES:
        kind, digits = frame_digits(instruction)
        parts.extend((
            f"{ascii(devices[instruction.device].alias)} @ {instruction.device}",
            f"register=0x{instruction.reg_addr:08X}",
            f"tx=0{kind}{digits} ({instruction.frame_bits} bits)",
        ))
    if instruction.rx is not None:
        parts.append(f"rx_offset={instruction.rx.offset} rx_bits={instruction.rx.bits} rx_order={instruction.rx.order.name}")
    for operand in VHDL_OPERANDS[opcode]:
        number = getattr(instruction, operand)
        if operand in ("value", "mask"):
            label = "expected" if operand == "value" else operand
            parts.append(f"{label}=0x{number:08X}")
        elif operand == "result_id":
            parts.append(f"id={number}")
        else:
            parts.append(f"{operand.removesuffix('_ms')}={number} ms")
    return "  ".join(parts)


def inspect_program(program: Program) -> str:
    device_rows = [
        ("CS", "DEVICE", "MODE", "MASTER ORDER", "ACTIVE", "REQ HZ", "NOM HZ", "HALF CLK",
         "SETUP NS", "HOLD NS", "INACTIVE NS", "SETUP CLK", "HOLD CLK", "INACTIVE CLK"),
        *(inspect_device(profile, program.clk_freq_hz) for profile in program.devices),
    ]
    columns = [max(map(len, column)) for column in zip(*device_rows)]
    # Keep one unusually long alias from padding every other device row.
    columns[1] = min(columns[1], 40)
    width = max(len("SOURCE"), *(len(instruction.source) for instruction in program.instructions))
    inactive = max(profile.inactive_cycles for profile in program.devices)
    return "\n".join([
        summary(program),
        f"System clock {program.clk_freq_hz} Hz, global inactive interval {inactive} clocks",
        "",
        *("  ".join(f"{cell:<{size}}" for cell, size in zip(row, columns)).rstrip() for row in device_rows),
        "",
        f"{'PC':>3}  {'SOURCE':<{width}}  INSTRUCTION",
        *(f"{pc:3}  {instruction.source:<{width}}  {inspect_instruction(instruction, program.devices)}"
          for pc, instruction in enumerate(program.instructions)),
    ])


@dataclass(frozen=True)
class Publication:
    status: str
    warnings: tuple[str, ...] = ()


@dataclass(frozen=True)
class ExistingOutput:
    data: bytes
    mode: int


UNSUPPORTED_LINK_ERRNOS = frozenset(
    number for number in (getattr(errno, name, None) for name in ("ENOTSUP", "EOPNOTSUPP", "ENOSYS"))
    if number is not None
)
# ERROR_INVALID_FUNCTION and ERROR_NOT_SUPPORTED, reported by Windows filesystems without links.
UNSUPPORTED_LINK_WINERRORS = frozenset((1, 50))
AMBIGUOUS_LINK_ERRNOS = frozenset((errno.EPERM, errno.EACCES))


def os_error_text(error: OSError) -> str:
    text = error.strerror or type(error).__name__
    winerror = getattr(error, "winerror", None)
    if winerror:
        return f"[WinError {winerror}] {text}"
    return f"[Errno {error.errno}] {text}" if error.errno else text


def hard_link_failure(error: OSError) -> str:
    if error.errno in UNSUPPORTED_LINK_ERRNOS or getattr(error, "winerror", None) in UNSUPPORTED_LINK_WINERRORS:
        reason = "the filesystem does not support the hard link used for atomic no-overwrite publication"
    elif error.errno in AMBIGUOUS_LINK_ERRNOS:
        reason = ("the hard link used for atomic no-overwrite publication was refused; the filesystem "
                  "may not support hard links, or linking is not permitted here")
    else:
        reason = "the hard link used for atomic no-overwrite publication could not be created"
    return (f"{reason} ({os_error_text(error)}); the output was not written. --force publishes by "
            "atomic replacement instead and can replace a file that another process creates at the same path")


def inspect_output(output: Path, input_identity: os.stat_result | None, path: str) -> os.stat_result | None:
    """Inspect the output directory entry without following a final symlink."""
    try:
        status = os.lstat(output)
    except FileNotFoundError:
        return None
    if S_ISLNK(status.st_mode):
        raise ConfigError("output file error", path, "choose an output that is not a symbolic link")
    if input_identity is not None and os.path.samestat(status, input_identity):
        raise ConfigError("output file error", path, "output refers to the input JSON file")
    if not S_ISREG(status.st_mode):
        raise ConfigError("output file error", path, "output must be a regular file")
    return status


def read_existing(output: Path, input_identity: os.stat_result | None, limit: int, path: str) -> ExistingOutput | None:
    """Validate the path and opened descriptor before reading an existing output."""
    status = inspect_output(output, input_identity, path)
    if status is None:
        return None
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)
    descriptor = os.open(output, flags)
    with open(descriptor, "rb") as stream:
        opened = os.fstat(stream.fileno())
        if not os.path.samestat(opened, status):
            raise ConfigError("output file error", path, "output changed during inspection, retry")
        if not S_ISREG(opened.st_mode):
            raise ConfigError("output file error", path, "output must be a regular file")
        current = inspect_output(output, input_identity, path)
        if current is None or not os.path.samestat(opened, current):
            raise ConfigError("output file error", path, "output changed during inspection, retry")
        return ExistingOutput(stream.read(limit), opened.st_mode)


def stage_output(directory: Path, data: bytes, mode: int | None, staged: list[Path]) -> Path:
    """Write data to a new temporary file beside the output and record it for cleanup."""
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    creation_mode = 0o666 if mode is None else mode
    for _ in range(100):
        temporary = directory / f".spi-{secrets.token_hex(8)}.tmp"
        try:
            descriptor = os.open(temporary, flags, creation_mode)
        except FileExistsError:
            continue
        staged.append(temporary)
        # Close before publication for Windows compatibility.
        with open(descriptor, "wb") as stream:
            if mode is not None:
                os.fchmod(stream.fileno(), mode)
            stream.write(data)
        return temporary
    raise FileExistsError(errno.EEXIST, "unable to create a unique temporary file")


def publish_output(input_path: Path, output: Path, data: bytes, force: bool, staged: list[Path]) -> str:
    path = ascii(output.name)
    try:
        same_path = output.resolve() == input_path.resolve()
    except RuntimeError as error:
        # Path.resolve raises RuntimeError for symlink loops on Python 3.10.
        if not str(error).startswith("Symlink loop"):
            raise
        raise ConfigError("output file error", path, "symbolic link loop") from None
    if same_path:
        raise ConfigError("output file error", path, "output refers to the input JSON file")
    try:
        input_identity = os.stat(input_path)
    except OSError:
        input_identity = None

    existing = read_existing(output, input_identity, len(data) + 1, path)
    if existing is not None:
        if existing.data == data:
            return "Unchanged"
        if not force:
            raise ConfigError("output file error", path, "output differs, use --force to replace it")
    # Forced replacement keeps the read/write permission bits of the replaced POSIX file.
    mode = S_IMODE(existing.mode) & 0o666 if existing is not None and os.name == "posix" else None
    temporary = stage_output(output.parent, data, mode, staged)
    if force:
        inspect_output(output, input_identity, path)
        temporary.replace(output)
        return "Generated"
    try:
        # Linking publishes the complete file and fails if any file now exists at the output path.
        output.hardlink_to(temporary)
    except FileExistsError:
        competitor = read_existing(output, input_identity, len(data) + 1, path)
        if competitor is None:
            raise ConfigError("output file error", path, "output appeared and disappeared during generation, retry")
        if competitor.data == data:
            return "Unchanged"
        raise ConfigError("output file error", path, "a different output appeared during generation and was not replaced")
    except OSError as error:
        raise ConfigError("output file error", path, hard_link_failure(error)) from None
    return "Generated"


def remove_staged(staged: list[Path]) -> tuple[str, ...]:
    warnings = []
    for temporary in staged:
        try:
            temporary.unlink(missing_ok=True)
        except OSError as error:
            warnings.append(f"warning: output file cleanup: {ascii(temporary.name)}: "
                            f"unable to remove temporary file ({os_error_text(error)})")
    return tuple(warnings)


def write_output(input_path: Path, output: Path, content: str, force: bool) -> Publication:
    """Publish content, keeping the primary result separate from cleanup warnings."""
    path = ascii(output.name)
    staged: list[Path] = []
    status = primary = None
    try:
        status = publish_output(input_path, output, content.encode("utf-8"), force, staged)
    except ConfigError as error:
        primary = error
    except OSError as error:
        primary = ConfigError("output file error", path, error.strerror or "unable to write")
    finally:
        warnings = remove_staged(staged)
    if primary is not None:
        primary.warnings = warnings
        raise primary
    return Publication(status, warnings)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    subcommands = parser.add_subparsers(dest="command", required=True)
    for command, help_text in (
        ("validate", "validate JSON and report the expanded program size"),
        ("inspect", "list the resolved instructions and their program counters"),
        ("generate", "write a synthesizable VHDL-93 package"),
    ):
        subcommand = subcommands.add_parser(command, help=help_text, description=help_text)
        subcommand.add_argument("input", type=Path, help="schema-v1 JSON input")
        if command == "generate":
            subcommand.add_argument("--output", type=Path, required=True, help="VHDL output file")
            subcommand.add_argument("--force", action="store_true", help="replace a different existing output file")
    args = parser.parse_args()
    try:
        program = load_program(args.input)
        if args.command == "validate":
            print(summary(program))
        elif args.command == "inspect":
            print(inspect_program(program))
        else:
            publication = write_output(args.input, args.output, emit_vhdl(program), args.force)
            print(f"{publication.status} {program.package_name} at {ascii(args.output.name)}")
            for warning in publication.warnings:
                print(warning, file=sys.stderr)
    except ConfigError as error:
        print(error, file=sys.stderr)
        for warning in error.warnings:
            print(warning, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

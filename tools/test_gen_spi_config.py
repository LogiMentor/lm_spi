# Copyright 2026 LogiMentor Srl
# SPDX-License-Identifier: Apache-2.0

import contextlib
import errno
import io
import json
import os
import random
import re
import socket
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch

import gen_spi_config
from gen_spi_config import (
    ConfigError, Opcode, Publication, RxField, RxOrder, emit_vhdl, inspect_program,
    load_program, main, normalize, parse_json, write_output,
)

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "tools/gen_spi_config.py"
REFERENCE = ROOT / "examples/config/board_config.json"
# Literal records transcribed from the handwritten example, with independently
# calculated timing and provenance in the listing.
GOLDEN = (ROOT / "tools/testdata/board_vhdl.txt").read_text(encoding="utf-8")
INSPECT_GOLDEN = (ROOT / "tools/testdata/board_inspect.txt").read_text(encoding="utf-8")


class Rejections(unittest.TestCase):
    def assert_rejection(self, function, value, category, path, detail=None):
        with self.subTest(path=path, category=category, detail=detail):
            with self.assertRaises(ConfigError) as failure:
                function(value)
            self.assertEqual(failure.exception.category, category)
            self.assertEqual(failure.exception.path, path)
            if detail:
                self.assertIn(detail, str(failure.exception))


class ParserTests(Rejections):
    def test_strict_json(self):
        for raw, path, detail in (
            (b'{"address":1,"address":2}', "address", "duplicate object key"),
            (b'{"devices":{"adc":{},"adc":{}}}', "devices.adc", "duplicate object key"),
            (b'{"devices":{"adc":{"address":1,"address":2}}}', "devices.adc.address", "duplicate object key"),
            (b'{"configuration":[{"verify":{"mask":1,"mask":2}}]}', "configuration[0].verify.mask", "duplicate"),
            (b'{"a":1,"\\u0061":2}', "a", "duplicate"),
            (b'{"x":[NaN]}', "x[0]", "nonstandard JSON constant NaN"),
            (b'{"x":Infinity}', "x", "nonstandard JSON constant Infinity"),
            (b'{"x":-Infinity}', "x", "nonstandard JSON constant -Infinity"),
            (b'{"x":}', "$", "line 1, column 6"),
            (b'{} {}', "$", "Extra data"),
            (b'{"x":"\xff"}', "$", "invalid UTF-8"),
            (b'\xef\xbb\xbf{}', "$", "without a BOM"),
            ('{}'.encode("utf-16"), "$", "invalid UTF-8"),
            (b'[' * 5000 + b']' * 5000, "$", "nesting"),
            (b' ' * (1024 * 1024 + 1), "$", "exceeds 1 MiB"),
            (b'{"x":' + b'9' * 1025 + b'}', "x", "1024 digits"),
        ):
            self.assert_rejection(parse_json, raw, "JSON error", path, detail)

    def test_escaped_path(self):
        self.assert_rejection(
            parse_json, b'{"a.b\\n":1,"a.b\\n":2}', "JSON error", "$['a.b\\n']", "duplicate"
        )


ADDRESS = {"field": "address"}
VALUE = {"field": "value"}
WRITE = {"op": "write", "device": "chip", "register": 0x12, "value": 0x34}
READ = {"op": "read", "device": "chip", "register": 0x12, "id": 255}
VERIFY = {"op": "verify", "device": "chip", "register": 0x12, "expected": 0x32, "mask": 0xF0}
POLL = {**VERIFY, "op": "wait_until", "poll_interval_ms": 7001, "timeout_ms": 7000}
DELAY = {"op": "delay", "delay_ms": 0}


def constant(value, bits):
    return {"constant": value, "bits": bits}


def part(field, offset, bits):
    return {"field": field, "offset_bits": offset, "bits": bits}


def read_template(tx, offset):
    return {"tx": tx, "rx": {"offset_bits": offset}}


def profile(**changes):
    return {
        "chip_select": 0, "spi_freq_hz": 3, "register_address_bits": 8, "register_data_bits": 8,
        "access": {"write": {"tx": [ADDRESS.copy(), VALUE.copy()]},
                   "read": read_template([constant(0xB, 4), ADDRESS.copy(), constant(0, 8)], 12)},
        **changes,
    }


def config(*operations, **changes):
    return {
        "schema_version": 1, "protocol": "spi", "name": "sample", "clk_freq_hz": 101,
        "devices": {"chip": profile()}, "configuration": list(operations), **changes,
    }


def group(first, last, bits, **changes):
    return {
        "first_register": first, "last_register": last, "register_data_bits": bits,
        "access": {"read": read_template([ADDRESS.copy(), constant(0, bits)], 8)}, **changes,
    }


def singleton_write(*value_segments):
    fixed = group(7, 7, 8, access={"write": {"tx": [constant("0b101", 3), *value_segments]}})
    return config({**WRITE, "register": 7, "value": "0xA5"}, devices={"chip": profile(register_groups=[fixed])})


class SchemaTests(Rejections):
    def rejects(self, value, path, detail=None, category="semantic error"):
        self.assert_rejection(normalize, value, category, path, detail)

    def test_top_level_structure(self):
        for name in config():
            value = config()
            del value[name]
            self.rejects(value, name, "required field", "structural error")
        for key, wrong in (
            ("schema_version", True), ("schema_version", 1.0), ("protocol", 1), ("protocol", None),
            ("name", 4), ("clk_freq_hz", True), ("clk_freq_hz", 10.0), ("clk_freq_hz", "100"),
            ("devices", []), ("configuration", {}), ("monitoring", []), ("startup_delay_ms", False),
        ):
            self.rejects(config(**{key: wrong}), key, category="structural error")
        self.rejects([], "$", category="structural error")
        self.rejects(config(frame_capacity=24), "frame_capacity", "unexpected field", "structural error")
        for key, invalid in (("schema_version", 0), ("schema_version", 2), ("protocol", "i2c"),
                             ("protocol", "SPI"), ("clk_freq_hz", 0), ("clk_freq_hz", 2**31),
                             ("startup_delay_ms", -1), ("startup_delay_ms", 65536)):
            self.rejects(config(**{key: invalid}), key)

    def test_package_names_and_aliases(self):
        for name in ("bad_", "a__b", "_bad", "Bad", "1bad", "é", "a\n", "a/b", "a;b",
                     "lm_spi_master", "lm_spi_seq", "example_program"):
            self.rejects(config(name=name), "name")
        self.assertEqual(normalize(config(name="signal")).package_name, "signal_pkg")
        self.assertEqual(normalize(config(name="a_5")).package_name, "a_5_pkg")
        self.rejects(config(devices={"": profile()}), "devices['']", category="structural error")
        alias = "device.\x1b\n☃"
        program = normalize(config({**READ, "device": alias}, devices={alias: profile()}))
        self.assertIn(ascii(alias), inspect_program(program))
        self.assertNotIn(alias, inspect_program(program))
        self.assertNotIn(ascii(alias), emit_vhdl(program))
        bad = config(devices={alias: profile(chip_select=-1)})
        self.rejects(bad, f"devices[{ascii(alias)}].chip_select")

    def test_chip_select_set_and_order(self):
        self.rejects(config(devices={}), "devices", "1 through 256")
        too_many = {str(i): profile(chip_select=i) for i in range(257)}
        self.rejects(config(devices=too_many), "devices", "1 through 256")
        self.rejects(config(devices={"a": profile(), "b": profile()}), "devices.b.chip_select", "duplicate")
        self.rejects(config(devices={"a": profile(), "b": profile(chip_select=2)}), "devices", "contiguous")
        self.rejects(config(devices={"chip": profile(chip_select=1)}), "devices", "contiguous")
        devices = {f"d{255-i}": profile(chip_select=i, spi_freq_hz=i + 1) for i in range(255, -1, -1)}
        first = normalize(config({**READ, "device": "d0"}, clk_freq_hz=512, devices=devices))
        second = normalize(config({**READ, "device": "d0"}, clk_freq_hz=512,
                                  devices=dict(reversed(list(devices.items())))))
        self.assertEqual(first, second)
        self.assertEqual(emit_vhdl(first), emit_vhdl(second))
        self.assertEqual(tuple(d.chip_select for d in first.devices), tuple(range(256)))
        self.assertEqual(first.instructions[0].device, 255)
        vhdl = emit_vhdl(first)
        self.assertIn("t_spi_device_array(0 to 255)", vhdl)
        self.assertEqual(list(map(int, re.findall(r"^    (\d+) => f_device_config", vhdl, re.MULTILINE))),
                         list(range(256)))

    def test_physical_fields(self):
        for field in ("chip_select", "spi_freq_hz", "register_address_bits", "register_data_bits"):
            device = profile()
            del device[field]
            self.rejects(config(devices={"chip": device}), f"devices.chip.{field}", "required", "structural error")
        self.rejects(config(devices={"chip": None}), "devices.chip", category="structural error")
        for field, invalid in (
            ("chip_select", -1), ("chip_select", 256), ("spi_freq_hz", 0), ("spi_freq_hz", 51),
            ("spi_mode", 4), ("ssel_active_level", 2), ("cs_setup_ns", -1),
            ("cs_hold_ns", 2**31), ("cs_inactive_ns", -1),
        ):
            self.rejects(config(devices={"chip": profile(**{field: invalid})}), f"devices.chip.{field}")
        for field in ("chip_select", "spi_freq_hz", "spi_mode", "ssel_active_level",
                      "cs_setup_ns", "cs_hold_ns", "cs_inactive_ns"):
            for wrong in (True, 1.0, "1"):
                self.rejects(config(devices={"chip": profile(**{field: wrong})}), f"devices.chip.{field}",
                             category="structural error")
        for field, value in (("msb_first", 1), ("msb_first", "true"), ("cpol", 0), ("cpha", 0)):
            self.rejects(config(devices={"chip": profile(**{field: value})}), f"devices.chip.{field}",
                         category="structural error")
        for mode, cpol, cpha in ((0, 0, 0), (1, 0, 1), (2, 1, 0), (3, 1, 1)):
            for serial, polarity in ((True, 0), (False, 1)):
                program = normalize(config(devices={"chip": profile(spi_mode=mode, msb_first=serial,
                                                                     ssel_active_level=polarity)}))
                vhdl = emit_vhdl(program)
                with self.subTest(mode=mode, serial=serial):
                    self.assertRegex(vhdl, rf"cpol\s+=> '{cpol}'")
                    self.assertRegex(vhdl, rf"cpha\s+=> '{cpha}'")
                    self.assertRegex(vhdl, rf"msb_first\s+=> {str(serial).lower()}")
                    self.assertRegex(vhdl, rf"ssel_active_level\s+=> '{polarity}'")

    def test_exact_timing(self):
        for clock, request, half in ((100, 50, 1), (101, 50, 2), (102, 50, 2), (101, 3, 17), (2, 1, 1)):
            program = normalize(config(clk_freq_hz=clock, devices={"chip": profile(spi_freq_hz=request)}))
            with self.subTest(clock=clock, request=request):
                self.assertEqual(program.devices[0].half_period, half)
                self.assertEqual((program.devices[0].setup_cycles, program.devices[0].hold_cycles,
                                  program.devices[0].inactive_cycles), (1, 1, 0))
        for clock, request in ((1, 1), (101, 51), (100, 51)):
            self.rejects(config(clk_freq_hz=clock, devices={"chip": profile(spi_freq_hz=request)}),
                         "devices.chip.spi_freq_hz", "floor")
        profiles = {
            "used": profile(cs_setup_ns=41, cs_hold_ns=40, cs_inactive_ns=81),
            "unused": profile(chip_select=1, cs_inactive_ns=101),
        }
        program = normalize(config(clk_freq_hz=50_000_000, devices=profiles))
        self.assertEqual((program.devices[0].setup_cycles, program.devices[0].hold_cycles,
                          program.devices[0].inactive_cycles), (3, 2, 5))
        self.assertIn("global inactive interval 6 clocks", inspect_program(program))
        self.assertEqual(normalize(config(clk_freq_hz=10**9, devices={
            "chip": profile(cs_setup_ns=2**31 - 1, cs_hold_ns=2**31 - 1, cs_inactive_ns=2**31 - 1),
        })).devices[0].inactive_cycles, 2**31 - 1)
        for field in ("cs_setup_ns", "cs_hold_ns", "cs_inactive_ns"):
            self.rejects(config(clk_freq_hz=2**31 - 1, devices={
                "chip": profile(), "unused": profile(chip_select=1, **{field: 10**9 + 1}),
            }), f"devices.unused.{field}", "rounded timing")

    def test_logical_format_constraints(self):
        for kind in ("address", "data"):
            stem = f"register_{kind}_"
            for width in (0, 33):
                self.rejects(config(devices={"chip": profile(**{stem + "bits": width})}), f"devices.chip.{stem}bits")
            for width in (16, 24, 32):
                self.rejects(config(devices={"chip": profile(**{stem + "bits": width})}),
                             f"devices.chip.{stem}byte_order", "required", "structural error")
            for width in (1, 7, 9, 15, 17, 31):
                self.rejects(config(devices={"chip": profile(**{stem + "bits": width, stem + "byte_order": "lsb_first"})}),
                             f"devices.chip.{stem}byte_order", "whole-byte")
            for field, invalid in ((stem + "bit_order", "MSB"), (stem + "byte_order", "MSB")):
                self.rejects(config(devices={"chip": profile(**{field: invalid})}), f"devices.chip.{field}")
            old = f"{kind}_byte_order"
            self.rejects(config(devices={"chip": profile(**{old: "msb_first"})}), f"devices.chip.{old}",
                         stem + "byte_order", "structural error")
        default = normalize(config(WRITE, READ))
        explicit = normalize(config(WRITE, READ, devices={
            "chip": profile(register_address_byte_order="lsb_first", register_data_byte_order="lsb_first"),
        }))
        self.assertEqual(default, explicit)
        for field in ("register_address_bits", "register_data_bits"):
            for wrong in (True, 8.0, "8"):
                self.rejects(config(devices={"chip": profile(**{field: wrong})}), f"devices.chip.{field}",
                             category="structural error")

    def test_invalid_operation_fields_and_types(self):
        for op in (WRITE, READ, VERIFY, POLL, DELAY):
            for field in op:
                value = dict(op)
                del value[field]
                self.rejects(config(value), f"configuration[0].{field}", "required", "structural error")
            self.rejects(config(dict(op, extra=True)), "configuration[0].extra", "unexpected", "structural error")
        for op in ("config_done", "loop_begin", "loop_end", "end_program", "READ", "\x1b", "exec"):
            self.rejects(config({"op": op}), "configuration[0].op", "unsupported")
        self.rejects(config({"op": False}), "configuration[0].op", category="structural error")
        self.rejects(config(1), "configuration[0]", category="structural error")
        self.rejects(config({**READ, "device": "unknown"}), "configuration[0].device", "unknown device")
        for operand, op in (("register", READ), ("value", WRITE), ("expected", VERIFY), ("mask", VERIFY)):
            for wrong in (True, 1.0, "123", "0b1", "0x", "0xgg", "-0x1", "1+2", {}, None):
                self.rejects(config({**op, operand: wrong}), f"configuration[0].{operand}", category="structural error")
            for wrong in (-1, 256, "0x100", "0x100000000"):
                self.rejects(config({**op, operand: wrong}), f"configuration[0].{operand}")
        for op, field, invalid in ((READ, "id", 256), (READ, "id", -1), (DELAY, "delay_ms", 65536),
                                   (POLL, "poll_interval_ms", 0), (POLL, "timeout_ms", 65536)):
            self.rejects(config({**op, field: invalid}), f"configuration[0].{field}")
            for invalid in ("1", True, 1.0):
                self.rejects(config({**op, field: invalid}), f"configuration[0].{field}", category="structural error")

    def test_masks_and_monitoring(self):
        self.rejects(config({**VERIFY, "mask": 0}), "configuration[0].mask", "nonzero")
        for wrong in (None, 0, 1, [], "true"):
            self.rejects(config({**WRITE, "verify": wrong}), "configuration[0].verify", category="structural error")
        for wrong in ({}, {"other": 1, "mask": 1}):
            key = "other" if wrong else "mask"
            self.rejects(config({**WRITE, "verify": wrong}), f"configuration[0].verify.{key}",
                         category="structural error")
        for wrong in (0, 0x100):
            self.rejects(config({**WRITE, "verify": {"mask": wrong}}), "configuration[0].verify.mask")
        for value, key in (({"interval_ms": 1}, "operations"), ({"operations": [READ]}, "interval_ms"),
                           ({"interval_ms": 1, "operations": {}, "other": 2}, "other"),
                           ({"interval_ms": 1, "operations": {}}, "operations")):
            self.rejects(config(monitoring=value), f"monitoring.{key}", category="structural error")
        self.rejects(config(monitoring={"interval_ms": 1, "operations": []}), "monitoring.operations", "at least one")
        for interval in (0, 65536):
            self.rejects(config(monitoring={"interval_ms": interval, "operations": [READ]}), "monitoring.interval_ms")
        self.rejects(config(monitoring={"interval_ms": 1, "operations": [DELAY]}), "monitoring.operations[0].op")
        self.rejects(config(monitoring={"interval_ms": 1, "operations": [{**READ, "register": 256}]}),
                     "monitoring.operations[0].register")


class TemplateTests(Rejections):
    def reject_tx(self, tx, location, detail=None, category="semantic error", direction="write"):
        template = {"tx": tx}
        if direction == "read":
            template["rx"] = {"offset_bits": 0}
        value = config(devices={"chip": profile(access={direction: template})})
        self.assert_rejection(normalize, value, category, f"devices.chip.access.{direction}.tx{location}", detail)

    def test_template_structure_and_unused_validation(self):
        for access, path, category in (
            ([], "", "structural error"), ({}, "", "semantic error"),
            ({"erase": {}}, ".erase", "structural error"), ({"write": []}, ".write", "structural error"),
            ({"write": {}}, ".write.tx", "structural error"),
            ({"write": {"rx": {}, "tx": []}}, ".write.rx", "structural error"),
            ({"read": {"tx": []}}, ".read.rx", "structural error"),
            ({"read": {"tx": [ADDRESS], "rx": {}}}, ".read.rx.offset_bits", "structural error"),
            ({"read": {"tx": [ADDRESS], "rx": []}}, ".read.rx", "structural error"),
            ({"read": {"tx": [ADDRESS], "rx": {"offset_bits": 0, "bits": 8}}}, ".read.rx.bits", "structural error"),
        ):
            self.assert_rejection(normalize, config(devices={"chip": profile(access=access)}),
                                  category, f"devices.chip.access{path}")
        for offset, category in ((-1, "semantic error"), (1, "semantic error"), (129, "semantic error"),
                                 (True, "structural error"), (1.0, "structural error")):
            self.assert_rejection(normalize, config(devices={"chip": profile(access={
                "read": read_template([ADDRESS], offset),
            })}), category, "devices.chip.access.read.rx.offset_bits")

    def test_bad_segments_and_coverage(self):
        cases = (
            ([], "", "nonempty", "semantic error"),
            ({}, "", "array", "structural error"),
            ([0], "[0]", "object", "structural error"),
            ([{"bits": 1}], "[0].constant", "required", "structural error"),
            ([{"constant": 1}], "[0].bits", "required", "structural error"),
            ([{"constant": 0, "bits": 1, "extra": 0}], "[0].extra", "unexpected", "structural error"),
            ([{"constant": 0, "field": "address"}], "[0].constant", "unexpected", "structural error"),
            ([{"field": "address", "bits": 4}], "[0].offset_bits", "required", "structural error"),
            ([{"field": "value", "offset_bits": 0}], "[0].bits", "required", "structural error"),
            ([{"field": "other"}], "[0].field", "unsupported", "semantic error"),
            ([part("address", -1, 1)], "[0].offset_bits", None, "semantic error"),
            ([part("address", 8, 1)], "[0].offset_bits", None, "semantic error"),
            ([part("address", True, 1)], "[0].offset_bits", "integer", "structural error"),
            ([part("value", 0, 0)], "[0].bits", None, "semantic error"),
            ([part("value", 5, 4)], "[0].bits", None, "semantic error"),
            ([ADDRESS, ADDRESS, VALUE], "[1]", "overlapping address", "semantic error"),
            ([ADDRESS, VALUE, part("value", 7, 1)], "[2]", "overlapping value", "semantic error"),
            ([part("address", 0, 5), part("address", 4, 4), VALUE], "[1]", "overlapping address", "semantic error"),
            ([part("address", 0, 4), VALUE], "", "every address bit", "semantic error"),
            ([ADDRESS, part("value", 0, 4)], "", "every value bit", "semantic error"),
            ([ADDRESS], "", "every value bit", "semantic error"),
            ([VALUE], "", "every address bit", "semantic error"),
            ([ADDRESS, VALUE, constant(0, 113)], "", "exceeds 128", "semantic error"),
            ([ADDRESS, VALUE, constant(0, 129)], "[2].bits", None, "semantic error"),
            ([constant(0, 0)], "[0].bits", None, "semantic error"),
            ([constant(0, True)], "[0].bits", "integer", "structural error"),
        )
        for tx, location, detail, category in cases:
            self.reject_tx(tx, location, detail, category)
        self.reject_tx([ADDRESS, VALUE], "[1].field", "unsupported", direction="read")
        for value in (8, "0x8", "0b1000", -1):
            self.reject_tx([constant(value, 3)], "[0].constant")
        for value in ("10", "0b2", "0xg", "0b", "0x", "0x1+1", True, 1.0):
            self.reject_tx([constant(value, 3)], "[0].constant", "0b-prefixed", "structural error")

    def test_partial_reference_golden(self):
        tx = [constant("0b10", 2), part("address", 0, 4), constant(0, 2), part("address", 4, 8), VALUE]
        program = normalize(config({**WRITE, "register": "0xABC", "value": "0x1234"}, devices={"chip": profile(
            register_address_bits=12, register_data_bits=16, register_data_byte_order="msb_first",
            access={"write": {"tx": tx}},
        )}))
        op = program.instructions[0]
        self.assertEqual((op.tx_frame, op.frame_bits, op.reg_addr), (0xA8BC1234, 32, 0xABC))
        self.assertIn('tx_frame   => f_frame(x"A8BC1234"),\n      frame_bits => 32', emit_vhdl(program))

    def test_reordered_fields_across_byte_boundary(self):
        # Address chronological 101001. Data chronological 00110100 00010010.
        tx = [part("value", 5, 7), part("address", 4, 2), part("value", 12, 4),
              constant("0x2", 3), part("address", 0, 4), part("value", 0, 5)]
        program = normalize(config({**WRITE, "register": 0x25, "value": 0x1234}, devices={"chip": profile(
            register_address_bits=6, register_address_bit_order="lsb_first",
            register_data_bits=16, register_data_byte_order="lsb_first",
            access={"write": {"tx": tx}},
        )}))
        wire = "1000001" "01" "0010" "010" "1010" "00110"
        op = program.instructions[0]
        self.assertEqual((op.tx_frame, op.frame_bits), (int(wire, 2), 25))
        self.assertIn(f'f_frame("{wire}")', emit_vhdl(program))

    def test_literal_widths_and_physical_order_independence(self):
        tx = [constant(0, 3), ADDRESS, VALUE, constant("0B001", 3)]
        values = []
        for physical_order in (True, False):
            program = normalize(config({**WRITE, "register": 1, "value": 0}, devices={"chip": profile(
                register_address_bits=1, register_data_bits=1, msb_first=physical_order,
                access={"write": {"tx": tx}},
            )}))
            values.append(program.instructions[0])
            self.assertIn('f_frame(x"11")', emit_vhdl(program))
        self.assertEqual(*values)
        program = normalize(config(WRITE, devices={"chip": profile(
            access={"write": {"tx": [constant(0, 112), ADDRESS, VALUE]}},
        )}))
        self.assertEqual(program.frame_capacity, 128)
        self.assertIn('f_frame(x"00000000000000000000000000001234")', emit_vhdl(program))
        singleton = group(0, 0, 1, access={"read": read_template([constant(1, 1)], 0)})
        program = normalize(config({**READ, "register": 0}, devices={"chip": profile(register_groups=[singleton])}))
        self.assertEqual(program.frame_capacity, 1)
        self.assertIn('f_frame("1")', emit_vhdl(program))
        self.assertIn('0 => f_device_config(', emit_vhdl(program))

    def test_four_rx_orders_golden(self):
        for byte, bit, order in (
            ("msb_first", "msb_first", RxOrder.rx_field_msb_first),
            ("lsb_first", "lsb_first", RxOrder.rx_field_lsb_first),
            ("lsb_first", "msb_first", RxOrder.rx_little_endian_bytes_msb_first),
            ("msb_first", "lsb_first", RxOrder.rx_big_endian_bytes_lsb_first),
        ):
            for offset in (0, 3, 7):
                program = normalize(config(READ, devices={"chip": profile(
                    register_data_bits=16, register_data_byte_order=byte, register_data_bit_order=bit,
                    access={"read": read_template([ADDRESS, constant(0, 15)], offset)},
                )}))
                self.assertEqual(program.instructions[0].rx, RxField(offset, 16, order))
                self.assertRegex(emit_vhdl(program), rf"rx_order\s+=> {order.name},")


class GroupTests(Rejections):
    def group_profile(self, **changes):
        return profile(register_groups=[
            group("0x10", "0x12", 3, register_data_bit_order="lsb_first", access={
                "read": read_template([constant("0b10", 2), ADDRESS, constant(0, 3)], 10),
            }),
            group("0x13", "0x15", 16, register_data_byte_order="lsb_first",
                  register_data_bit_order="msb_first", access={
                "write": {"tx": [VALUE, constant(0xB, 4), ADDRESS]},
            }),
        ], **changes)

    def test_group_selection_and_literal_frames(self):
        operations = [{**READ, "register": reg} for reg in (15, 16, 18, 22)]
        operations.extend({**WRITE, "register": reg, "value": "0x1234"} for reg in (19, 21))
        device = self.group_profile(register_data_byte_order="msb_first")
        program = normalize(config(*operations, devices={"chip": device}))
        self.assertEqual([(i.tx_frame, i.frame_bits, i.rx) for i in program.instructions[:6]], [
            (0xB0F00, 20, RxField(12, 8, RxOrder.rx_field_msb_first)),
            (0b1000010000000, 13, RxField(10, 3, RxOrder.rx_field_lsb_first)),
            (0b1000010010000, 13, RxField(10, 3, RxOrder.rx_field_lsb_first)),
            (0xB1600, 20, RxField(12, 8, RxOrder.rx_field_msb_first)),
            (0x3412B13, 28, None),
            (0x3412B15, 28, None),
        ])
        self.assertIn('f_frame("1000010010000")', emit_vhdl(program))
        self.assertIn('f_frame(x"3412B13")', emit_vhdl(program))
        device["register_groups"].reverse()
        reordered = normalize(config(*operations, devices={"chip": device}))
        self.assertEqual(program, reordered)
        self.assertEqual(emit_vhdl(program), emit_vhdl(reordered))

    def test_inclusive_upper_boundary(self):
        value = config(READ, devices={"chip": self.group_profile()})
        instruction = normalize(value).instructions[0]
        self.assertEqual((instruction.tx_frame, instruction.frame_bits, instruction.rx),
                         (0b1000010010000, 13, RxField(10, 3, RxOrder.rx_field_lsb_first)))

    def test_group_access_overrides_default(self):
        device = self.group_profile()
        for op, path, detail in (
            ({**WRITE, "value": 7}, "configuration[0]", "write access"),
            ({**READ, "register": 0x13}, "configuration[0]", "read access"),
            ({**WRITE, "register": 0x15, "verify": True}, "configuration[0].verify", "read access"),
        ):
            self.assert_rejection(normalize, config(op, devices={"chip": device}), "semantic error", path, detail)

    def test_groups_only_and_singleton(self):
        dev = profile()
        del dev["access"], dev["register_data_bits"]
        for groups in ([], [group(0x12, 0x12, 4, access={"read": read_template([constant(0x6, 4)], 0)})]):
            dev["register_groups"] = groups
            if groups:
                program = normalize(config(READ, devices={"chip": dev}))
                op = program.instructions[0]
                self.assertEqual((op.reg_addr, op.tx_frame, op.frame_bits), (0x12, 0x6, 4))
                self.assert_rejection(normalize, config({**READ, "register": 0x13}, devices={"chip": dev}),
                                      "semantic error", "configuration[0].register", "no default")
            else:
                self.assert_rejection(normalize, config(devices={"chip": dev}), "semantic error",
                                      "devices.chip", "at least one register group")
        self.assert_rejection(normalize, config(devices={"chip": {**dev, "register_data_bits": 4}}),
                              "structural error", "devices.chip.register_data_bits", "unexpected")

    def test_singleton_write_requires_full_value(self):
        instruction = normalize(singleton_write(VALUE)).instructions[0]
        self.assertEqual((instruction.opcode, instruction.reg_addr), (Opcode.op_write, 7))
        self.assertEqual((instruction.tx_frame, instruction.frame_bits), (0b10110100101, 11))
        for value_segments in ((), (part("value", 0, 7),)):
            self.assert_rejection(normalize, singleton_write(*value_segments), "semantic error",
                                  "devices.chip.register_groups[0].access.write.tx",
                                  "TX segments must cover every value bit exactly once")

    def test_invalid_and_unused_groups(self):
        for groups, suffix, category, detail in (
            ({}, "", "structural error", "array"),
            ([[]], "[0]", "structural error", "object"),
            ([group(1, 2, 8), group(2, 3, 8)], "[1].first_register", "semantic error", "overlaps"),
            ([group(1, 2, 8), group(1, 2, 8)], "[1].first_register", "semantic error", "overlaps"),
            ([group(2, 1, 8)], "[0].first_register", "semantic error", "exceeds"),
            ([group(0, 256, 8)], "[0].last_register", "semantic error", "width"),
            ([group("0b1", 2, 8)], "[0].first_register", "structural error", "hexadecimal"),
            ([group(True, 2, 8)], "[0].first_register", "structural error", "integer"),
            ([group(1, 2, 8, spi_mode=3)], "[0].spi_mode", "structural error", "unexpected"),
            ([group(1, 2, 8, register_address_bits=8)], "[0].register_address_bits", "structural error", "unexpected"),
            ([group(1, 2, 8, register_address_bit_order="lsb_first")], "[0].register_address_bit_order",
             "structural error", "unexpected"),
            ([group(1, 2, 8, data_byte_order="lsb_first")], "[0].data_byte_order",
             "structural error", "register_data_byte_order"),
            ([group(1, 2, 16)], "[0].register_data_byte_order", "structural error", "required"),
            ([group(1, 2, 8, access={"read": read_template([constant(0, 8)], 0)})],
             "[0].access.read.tx", "semantic error", "every address"),
            ([group(1, 1, 8, access={"read": read_template([part("address", 1, 7), constant(0, 8)], 0)})],
             "[0].access.read.tx", "semantic error", "every address"),
        ):
            self.assert_rejection(normalize, config(devices={"chip": profile(register_groups=groups)}),
                                  category, f"devices.chip.register_groups{suffix}", detail)
        for key in group(1, 2, 8):
            incomplete = group(1, 2, 8)
            del incomplete[key]
            self.assert_rejection(normalize, config(devices={"chip": profile(register_groups=[incomplete])}),
                                  "structural error", f"devices.chip.register_groups[0].{key}", "required")
        device = profile(register_data_bits=16, register_data_byte_order="msb_first",
                         access={"write": {"tx": [ADDRESS, VALUE]}}, register_groups=[group(1, 2, 16)])
        self.assert_rejection(normalize, config(devices={"chip": device}), "structural error",
                              "devices.chip.register_groups[0].register_data_byte_order", "required")


class ExpansionTests(Rejections):
    def test_minimal_finite_and_unused_large_templates(self):
        device = profile(access={"read": read_template([ADDRESS, constant(0, 120)], 120)})
        program = normalize(config(devices={"chip": device}, startup_delay_ms=0))
        self.assertEqual(program.frame_capacity, 1)
        self.assertFalse(program.periodic)
        self.assertEqual([i.opcode for i in program.instructions], [Opcode.op_config_done, Opcode.op_end_program])
        self.assertEqual([i.source for i in program.instructions], ["(end of configuration)", "(end of program)"])
        self.assertEqual(len(program.devices), 1)
        self.assertIn("C_FRAME_BITS  : positive := 1", emit_vhdl(program))
        self.assertEqual(normalize(config(READ, devices={"chip": device})).frame_capacity, 128)

    def test_finite_expansion_and_verify_read_frame(self):
        program = normalize(config(
            {**WRITE, "verify": True}, {**WRITE, "verify": False},
            {**WRITE, "verify": {"mask": "0x81"}}, READ, VERIFY, DELAY, POLL, startup_delay_ms=65535,
        ))
        self.assertEqual([i.source for i in program.instructions], [
            "startup_delay_ms", "configuration[0]", "configuration[0].verify", "configuration[1]",
            "configuration[2]", "configuration[2].verify", "configuration[3]", "configuration[4]",
            "configuration[5]", "configuration[6]", "(end of configuration)", "(end of program)",
        ])
        self.assertEqual([i.opcode for i in program.instructions], [
            Opcode.op_delay, Opcode.op_write, Opcode.op_verify, Opcode.op_write, Opcode.op_write,
            Opcode.op_verify, Opcode.op_read, Opcode.op_verify, Opcode.op_delay, Opcode.op_wait_until,
            Opcode.op_config_done, Opcode.op_end_program,
        ])
        self.assertEqual(program.instructions[0].delay_ms, 65535)
        self.assertEqual(program.instructions[8].delay_ms, 0)
        written, verified = program.instructions[1:3]
        self.assertEqual((written.tx_frame, written.frame_bits, written.rx, written.value), (0x1234, 16, None, 0))
        self.assertEqual((verified.tx_frame, verified.frame_bits, verified.rx, verified.value, verified.mask),
                         (0xB1200, 20, RxField(12, 8, RxOrder.rx_field_msb_first), 0x34, 0xFF))
        self.assertEqual(program.instructions[5].mask, 0x81)
        self.assertEqual(program.instructions[6].result_id, 255)
        self.assertEqual((program.instructions[7].value, program.instructions[7].mask), (0x32, 0xF0))
        self.assertEqual((program.instructions[9].poll_ms, program.instructions[9].timeout_ms), (7001, 7000))
        self.assertEqual(normalize(config({**WRITE, "verify": True})).frame_capacity, 20)

    def test_periodic_all_register_operations_and_duplicate_ids(self):
        program = normalize(config(monitoring={
            "interval_ms": 65535, "operations": [READ, READ, {**WRITE, "verify": True}, VERIFY, POLL],
        }))
        self.assertTrue(program.periodic)
        self.assertEqual(program.instructions[-1].loop_ms, 65535)
        self.assertEqual([i.source for i in program.instructions], [
            "(end of configuration)", "monitoring", "monitoring.operations[0]", "monitoring.operations[1]",
            "monitoring.operations[2]", "monitoring.operations[2].verify", "monitoring.operations[3]",
            "monitoring.operations[4]", "monitoring.interval_ms",
        ])
        self.assertEqual([i.result_id for i in program.instructions if i.opcode is Opcode.op_read], [255, 255])
        self.assertEqual(program.frame_capacity, 20)

    def test_wait_until_timeout_allows_one_attempt(self):
        # The timeout must cover setup + (2N - 1) * H + hold + 5 system-clock cycles.
        read = {"read": read_template([ADDRESS.copy()], 0)}
        for clock, changes, minimum, cycles in (
            (101, {}, 6624, 670),
            (100_000, {"spi_freq_hz": 50_000, "access": read, "cs_setup_ns": 790_000}, 1, 100),
            (100_000, {"spi_freq_hz": 50_000, "access": read, "cs_setup_ns": 800_000}, 2, 101),
            (100_000, {"spi_freq_hz": 50_000, "access": read, "cs_hold_ns": 800_000}, 2, 101),
            (1_000_000, {"spi_freq_hz": 7_000, "access": read}, 2, 1087),
            (101, {"spi_freq_hz": 50, "access": read}, 357, 37),
        ):
            devices = {"chip": profile(**changes)}
            for path, build in (
                ("configuration[0]", lambda op: config(op, clk_freq_hz=clock, devices=devices)),
                ("monitoring.operations[0]", lambda op: config(
                    clk_freq_hz=clock, devices=devices, monitoring={"interval_ms": 1, "operations": [op]})),
            ):
                with self.subTest(clock=clock, changes=changes, path=path):
                    accepted = normalize(build({**POLL, "timeout_ms": minimum}))
                    self.assertIn(minimum, [i.timeout_ms for i in accepted.instructions])
                    if minimum > 1:
                        self.assert_rejection(
                            normalize, build({**POLL, "timeout_ms": minimum - 1}), "semantic error",
                            f"{path}.timeout_ms", f"requested {minimum - 1} ms, but one ",
                        )
                        self.assert_rejection(
                            normalize, build({**POLL, "timeout_ms": minimum - 1}), "semantic error",
                            f"{path}.timeout_ms", f"requires at least {minimum} ms ({cycles} system-clock cycles)",
                        )

    def test_wait_until_minimum_above_supported_timeout(self):
        self.assert_rejection(
            normalize, config({**POLL, "timeout_ms": 65535}, clk_freq_hz=2, devices={"chip": profile(spi_freq_hz=1, access={
                "read": read_template([ADDRESS.copy(), constant(0, 120)], 0)})}),
            "semantic error", "configuration[0].timeout_ms", "above the supported maximum of 65535 ms",
        )

    def test_access_directions_and_automatic_verify(self):
        full = profile()
        for direction, unsupported in (("read", (WRITE,)), ("write", (READ, VERIFY, POLL, {**WRITE, "verify": True}))):
            device = {**full, "access": {direction: full["access"][direction]}}
            for op in unsupported:
                path = "configuration[0].verify" if "verify" in op else "configuration[0]"
                self.assert_rejection(normalize, config(op, devices={"chip": device}), "semantic error",
                                      path, "does not support")
        write_only = {**full, "access": {"write": full["access"]["write"]}}
        self.assertEqual(normalize(config({**WRITE, "verify": False}, devices={"chip": write_only})).frame_capacity, 16)

    def test_expanded_size_boundaries(self):
        automatic = {**WRITE, "verify": True}
        for operations in ([READ] * 254, [automatic] * 127):
            program = normalize(config(*operations))
            self.assertEqual(len(program.instructions), 256)
            self.assertEqual(program.instructions[255].opcode, Opcode.op_end_program)
            self.assert_rejection(normalize, config(*operations, READ), "semantic error", "program", "257")
        self.assert_rejection(normalize, config(*([automatic] * 127), startup_delay_ms=1),
                              "semantic error", "program", "127 automatic verifies, 1 startup delay")
        monitoring = {"interval_ms": 1, "operations": [automatic] * 126 + [READ]}
        self.assertEqual(len(normalize(config(monitoring=monitoring)).instructions), 256)
        self.assert_rejection(normalize, config(monitoring=monitoring, startup_delay_ms=1),
                              "semantic error", "program", "3 structural instructions")

    def test_board_literal_goldens_and_source_free_emission(self):
        program = load_program(REFERENCE)
        self.assertEqual(emit_vhdl(program).encode("utf-8"), GOLDEN.encode("utf-8"))
        self.assertEqual(inspect_program(program) + "\n", INSPECT_GOLDEN)
        changed = replace(program, instructions=tuple(replace(i, source="dummy") for i in program.instructions))
        self.assertEqual(emit_vhdl(changed), GOLDEN)
        self.assertNotEqual(inspect_program(changed), inspect_program(program))


def wire_indices(width, byte_lsb, bit_lsb):
    """Reference model maps each chronological slot to a numerical bit index."""
    if width <= 8 or width % 8:
        return list(range(width)) if bit_lsb else list(range(width - 1, -1, -1))
    return [
        8 * (slot if byte_lsb else width // 8 - 1 - slot) + (bit if bit_lsb else 7 - bit)
        for slot in range(width // 8) for bit in range(8)
    ]


def wire_bits(value, indices):
    return "".join(str((value >> index) & 1) for index in indices)


def ordered_fields(width, bit_lsb, byte_lsb, kind):
    result = {f"register_{kind}_bits": width, f"register_{kind}_bit_order": "lsb_first" if bit_lsb else "msb_first"}
    if width in (16, 24, 32):
        result[f"register_{kind}_byte_order"] = "lsb_first" if byte_lsb else "msb_first"
    return result


class FrameOracleTests(unittest.TestCase):
    def test_independent_wire_oracle(self):
        rng = random.Random(190193)
        counts = [0, 0, 0, 0]
        for width in range(1, 33):
            limit = (1 << width) - 1
            walking_one = 1 << (width // 2)
            for bit_lsb in (False, True):
                for byte_lsb in ((False, True) if width in (16, 24, 32) else (False,)):
                    for value in (0, limit, walking_one, limit ^ walking_one, rng.randrange(limit + 1)):
                        self.check_program(rng, width, value, bit_lsb, byte_lsb, counts)
        # 350 base configurations (70 width/order combinations * 5 values), each run in both physical serializations.
        self.assertEqual(counts, [700, 2100, 1400, 2100])

    def check_program(self, rng, width, value, bit_lsb, byte_lsb, counts):
        register = rng.randrange(1 << width)
        mask = 1 << rng.randrange(width)
        address_indices = wire_indices(width, not byte_lsb, not bit_lsb)
        data_indices = wire_indices(width, byte_lsb, bit_lsb)
        fields = {"address": wire_bits(register, address_indices), "value": wire_bits(value, data_indices)}

        segments = []
        expected_chunks = []
        for field in ("address", "value"):
            start = 0
            while start < width:
                size = min(width - start, rng.randint(1, 9))
                segments.append({"field": field} if size == width else part(field, start, size))
                expected_chunks.append(fields[field][start:start + size])
                start += size
        pairs = list(zip(segments, expected_chunks))
        rng.shuffle(pairs)
        fill = rng.randint(1, 128 - 2 * width)
        fill_bits = "0" + "1" * (fill - 1)
        pairs.insert(rng.randrange(len(pairs) + 1), (constant("0b" + fill_bits, fill), fill_bits))
        write_tx, chunks = zip(*pairs)
        write_bits = "".join(chunks)
        offset = rng.randrange(0, 128 - width + 1)
        read_width = max(width + 1, offset + width)
        read_bits = "1" + fields["address"] + "0" * (read_width - width - 1)
        selected = group(register, register, width, **ordered_fields(width, bit_lsb, byte_lsb, "data"), access={
            "write": {"tx": list(write_tx)},
            "read": read_template([constant(1, 1), ADDRESS] +
                                  ([constant(0, read_width - width - 1)] if read_width > width + 1 else []), offset),
        })
        # A distinct default ensures both the data format and the template must come from the group.
        tested = profile(chip_select=1, **ordered_fields(width, not bit_lsb, not byte_lsb, "address"),
                         register_groups=[selected], access={"write": {"tx": [ADDRESS, VALUE]}})
        write = {**WRITE, "device": "a_tested", "register": hex(register), "value": value, "verify": {"mask": hex(mask)}}
        read = {**READ, "device": "a_tested", "register": register}
        expected = (write_bits, read_bits, read_bits)
        sources = ("configuration[0]", "configuration[0].verify", "configuration[1]")
        first = None
        for physical_msb in (True, False):
            with self.subTest(width=width, bit_lsb=bit_lsb, byte_lsb=byte_lsb, value=value, physical_msb=physical_msb):
                program = normalize(config(write, read, devices={
                    "a_tested": {**tested, "msb_first": physical_msb}, "z_unused": profile(),
                }))
                counts[0] += 1
                instructions = program.instructions[:3]
                if first is None:
                    first = instructions
                else:
                    self.assertEqual(first, instructions)
                for index, (instruction, bits, source) in enumerate(zip(instructions, expected, sources)):
                    self.assertEqual((instruction.tx_frame, instruction.frame_bits), (int(bits, 2), len(bits)))
                    counts[1] += 1
                    self.assertEqual((instruction.device, instruction.reg_addr, instruction.source), (1, register, source))
                    counts[3] += 1
                    if index != 0:
                        rx = instruction.rx
                        self.assertEqual((rx.offset, rx.bits), (offset, width))
                        # Recover numerical RX data using independently enumerated destinations for each RTL order.
                        wire = "0" * offset + wire_bits(value, data_indices)
                        slot_orders = {
                            RxOrder.rx_field_msb_first: list(range(width - 1, -1, -1)),
                            RxOrder.rx_field_lsb_first: list(range(width)),
                            RxOrder.rx_little_endian_bytes_msb_first: wire_indices(width, True, False),
                            RxOrder.rx_big_endian_bytes_lsb_first: wire_indices(width, False, True),
                        }
                        destinations = slot_orders[rx.order]
                        self.assertEqual(destinations, data_indices)
                        logical = sum(int(wire[rx.offset + slot]) * 2**bit for slot, bit in enumerate(destinations))
                        self.assertEqual(logical, value)
                        counts[2] += 1
                self.assertEqual((instructions[1].value, instructions[1].mask), (value, mask))
                self.assertEqual(program.frame_capacity, max(map(len, expected)))


class CliTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="spi config suite ")
        self.addCleanup(self.directory.cleanup)
        self.scratch = Path(self.directory.name)
        self.source = self.scratch / "input board.json"
        self.source.write_bytes(REFERENCE.read_bytes())
        self.output = self.scratch / "output package.vhd"

    def cli(self, *args, status=0, diagnostic=None, cwd=None):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), *map(str, args)], cwd=cwd or self.scratch,
            capture_output=True, encoding="utf-8", timeout=15, check=False,
        )
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        if diagnostic:
            self.assertIn(diagnostic, result.stderr)
            self.assertEqual(result.stdout, "")
        else:
            self.assertEqual(result.stderr, "")
        return result.stdout

    def test_help(self):
        for command in ((), ("validate",), ("inspect",), ("generate",)):
            with self.subTest(command=command):
                self.assertIn("usage:", self.cli(*command, "--help"))

    def test_validate_and_inspect(self):
        summary = self.cli("validate", self.source.name)
        self.assertEqual(summary, "Valid schema v1 SPI program board_config (board_config_pkg), "
                                  "2 devices, 12 instructions, periodic, frame capacity 32 bits\n")
        self.assertEqual(self.cli("inspect", self.source.name), INSPECT_GOLDEN)
        self.assertFalse(self.output.exists())

    def test_cli_errors_and_streams(self):
        self.cli("generate", self.source.name, status=2, diagnostic="--output")
        self.cli("validate", "absent.json", status=1, diagnostic="input file error:")
        self.source.write_bytes(b'{"name":}')
        for command in ("validate", "inspect"):
            self.cli(command, self.source.name, status=1, diagnostic="JSON error: $: line 1")
        self.source.write_bytes(
            b'{"schema_version": true, "protocol": "spi", "name": "s", '
            b'"clk_freq_hz": 2, "devices": {}, "configuration": []}'
        )
        self.cli("validate", self.source.name, status=1, diagnostic="structural error: schema_version:")

    def assert_rejected_input(self, source, diagnostic):
        initial_paths = set(self.scratch.iterdir())
        for command in ("validate", "inspect"):
            self.cli(command, source, status=1, diagnostic=diagnostic)
        generate = ("generate", source, "--output", self.output, "--force")
        self.cli(*generate, status=1, diagnostic=diagnostic)
        self.assertEqual(set(self.scratch.iterdir()), initial_paths)
        self.output.write_bytes(b"keep this output")
        self.cli(*generate, status=1, diagnostic=diagnostic)
        self.assertEqual(self.output.read_bytes(), b"keep this output")
        self.assertEqual(set(self.scratch.iterdir()), initial_paths | {self.output})

    def test_directory_input(self):
        source = self.scratch / "directory.json"
        source.mkdir()
        diagnostic = "input file error: 'directory.json':"
        if os.name == "posix":
            diagnostic += " input must be a regular file"
        self.assert_rejected_input(source, diagnostic)

    @unittest.skipUnless(hasattr(os, "mkfifo"), "named FIFO creation requires os.mkfifo")
    def test_fifo_input_without_writer(self):
        source = self.scratch / "fifo.json"
        os.mkfifo(source)
        self.assert_rejected_input(source, "input file error: 'fifo.json': input must be a regular file")

    @unittest.skipUnless(os.name == "posix", "requires a POSIX character device")
    def test_character_device_input(self):
        source = Path(os.devnull)
        if not stat.S_ISCHR(source.stat().st_mode):
            self.skipTest("the null device is not a character device")
        self.assert_rejected_input(source, f"input file error: {source.name!r}: input must be a regular file")

    @unittest.skipUnless(os.name == "posix" and hasattr(socket, "AF_UNIX"), "requires a POSIX Unix-domain socket")
    def test_unix_socket_input(self):
        source = self.scratch / "sock"
        with socket.socket(socket.AF_UNIX) as server:
            server.bind(str(source))
            self.assert_rejected_input(source, "input file error: 'sock':")

    def test_symlink_to_regular_input(self):
        alias = self.scratch / "input link.json"
        try:
            alias.symlink_to(self.source)
        except NotImplementedError:
            self.skipTest("symbolic links are unavailable")
        except OSError as error:
            if error.errno in (errno.EACCES, errno.EPERM, errno.ENOSYS, errno.ENOTSUP):
                self.skipTest(f"cannot create symbolic links here: {error}")
            raise
        self.assertEqual(self.cli("validate", alias), self.cli("validate", self.source))
        self.assertEqual(self.cli("inspect", alias), INSPECT_GOLDEN)
        self.assertIn("Generated", self.cli("generate", alias, "--output", self.output))
        self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))

    def test_missing_input(self):
        self.assert_rejected_input(self.scratch / "missing.json", "input file error: 'missing.json':")

    @unittest.skipUnless(os.name == "posix", "requires POSIX read permission bits")
    def test_unreadable_input(self):
        self.source.chmod(0)
        self.addCleanup(self.source.chmod, 0o600)
        if os.access(self.source, os.R_OK):
            self.skipTest("current user can read files regardless of mode")
        self.assert_rejected_input(self.source, "input file error: 'input board.json':")

    def test_input_size_limit(self):
        data = self.source.read_bytes().ljust(gen_spi_config.MAX_INPUT_BYTES, b" ")
        self.source.write_bytes(data)
        self.assertIn("Valid schema v1", self.cli("validate", self.source))
        self.source.write_bytes(data + b" ")
        self.assert_rejected_input(self.source, "JSON error: $: input exceeds 1 MiB")

    def test_input_descriptor_closed_after_rejection(self):
        descriptor = os.open(self.source, os.O_RDONLY)
        try:
            nonregular = os.stat_result((stat.S_IFIFO,) + (0,) * 9)
            with patch.object(os, "open", return_value=descriptor), patch.object(os, "fstat", return_value=nonregular):
                with self.assertRaisesRegex(ConfigError, "input must be a regular file"):
                    load_program(self.source)
            with self.assertRaises(OSError) as failure:
                os.fstat(descriptor)
            self.assertEqual(failure.exception.errno, errno.EBADF)
        finally:
            with contextlib.suppress(OSError):
                os.close(descriptor)

    def test_write_unchanged_conflict_and_force(self):
        args = ("generate", self.source.name, "--output", self.output.name)
        self.assertIn("Generated", self.cli(*args))
        self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))
        self.assertIn("Unchanged", self.cli(*args))
        self.output.write_bytes(b"other content")
        self.cli(*args, status=1, diagnostic="use --force")
        self.assertEqual(self.output.read_bytes(), b"other content")
        self.assertIn("Generated", self.cli(*args, "--force"))
        self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))

    def test_concurrent_identical_cli_generation(self):
        arguments = ("generate", self.source, "--output", self.output)
        with ThreadPoolExecutor(max_workers=8) as executor:
            outcomes = list(executor.map(lambda _: self.cli(*arguments), range(8)))
        self.assertEqual(sum(output.startswith("Generated") for output in outcomes), 1)
        self.assertEqual(sum(output.startswith("Unchanged") for output in outcomes), 7)
        self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))
        self.assertEqual(set(self.scratch.iterdir()), {self.source, self.output})

    def test_refuse_input_aliases_and_nonregular_output(self):
        original = self.source.read_bytes()
        args = ("generate", self.source.name, "--output")
        for path in (self.source, f"./{self.source.name}"):
            self.cli(*args, path, "--force", status=1, diagnostic="refers to the input JSON file")
        alias = self.scratch / "hard link.json"
        os.link(self.source, alias)
        self.cli(*args, alias, "--force", status=1, diagnostic="refers to the input JSON file")
        self.assertEqual(alias.read_bytes(), original)
        self.assertEqual(self.source.read_bytes(), original)
        self.cli(*args, self.scratch, "--force", status=1, diagnostic="regular file")
        self.cli(*args, self.scratch / "unknown directory" / "out.vhd", status=1, diagnostic="output file error:")
        self.assertFalse((self.scratch / "unknown directory").exists())

    @unittest.skipIf(os.name == "nt", "creating symlinks on Windows requires an optional privilege")
    def test_refuse_symbolic_links(self):
        alias = self.scratch / "symbolic link.json"
        alias.symlink_to(self.source)
        self.cli("generate", self.source.name, "--output", alias, "--force", status=1,
                 diagnostic="refers to the input JSON file")
        alias.unlink()
        alias.symlink_to(self.output)
        self.cli("generate", self.source.name, "--output", alias, "--force", status=1, diagnostic="symbolic link")
        self.assertFalse(self.output.exists())

    def test_validate_before_output(self):
        value = json.loads(self.source.read_bytes())
        value["monitoring"]["operations"][-1]["id"] = 256
        self.source.write_text(json.dumps(value), encoding="utf-8")
        args = ("generate", self.source.name, "--output", self.output.name, "--force")
        self.cli(*args, status=1, diagnostic="semantic error: monitoring.operations[2].id:")
        self.assertFalse(self.output.exists())
        self.output.write_bytes(b"keep this output")
        self.cli(*args, status=1, diagnostic="semantic error: monitoring.operations[2].id:")
        self.assertEqual(self.output.read_bytes(), b"keep this output")
        self.assertEqual(set(self.scratch.iterdir()), {self.source, self.output})

    def test_singleton_write_without_value_publishes_nothing(self):
        self.source.write_text(json.dumps(singleton_write()), encoding="utf-8")
        self.cli("generate", self.source, "--output", self.output, status=1,
                 diagnostic="semantic error: devices.chip.register_groups[0].access.write.tx: "
                            "TX segments must cover every value bit exactly once")
        self.assertEqual(set(self.scratch.iterdir()), {self.source})

    def test_failed_publication_cleans_temp_and_preserves_output(self):
        self.output.write_bytes(b"original")
        with patch.object(Path, "replace", side_effect=PermissionError(13, "simulated publication failure")):
            with self.assertRaisesRegex(ConfigError, "output file error:.*simulated publication failure"):
                write_output(self.source, self.output, GOLDEN, force=True)
        self.assertEqual(self.output.read_bytes(), b"original")
        self.assertEqual(set(self.scratch.iterdir()), {self.source, self.output})

    def test_generate_deterministic_bytes_in_different_directories(self):
        with tempfile.TemporaryDirectory(prefix="spi other directory ") as alternate:
            other = Path(alternate)
            same = other / "same input.json"
            same.write_bytes(self.source.read_bytes())
            self.cli("generate", same, "--output", other / "first.vhd", cwd=other)

            variant = json.loads(self.source.read_bytes())
            variant["devices"] = dict(reversed(list(variant["devices"].items())))
            variant["devices"]["adc"]["access"]["read"]["tx"][0]["constant"] = "0X1"
            variant["devices"]["pll"]["access"]["read"]["tx"][0]["constant"] = 5
            variant["configuration"][0].update(register="0X5", value=4660)
            variant["configuration"][1].update(register="0x06", value="0X3456")
            variant["configuration"][2].update(register="0x3", expected=1, mask="0X01")
            variant["monitoring"]["operations"][0]["register"] = "0X0003"
            same.write_bytes(json.dumps(variant, indent=4).encode("utf-8") + b"\n\t ")
            self.cli("generate", same.name, "--output", other / "second.vhd", cwd=other)
            self.cli("generate", self.source.name, "--output", self.output.name)
            data = self.output.read_bytes()
            self.assertEqual(data, (other / "first.vhd").read_bytes())
            self.assertEqual(data, (other / "second.vhd").read_bytes())
            self.assertEqual(data, GOLDEN.encode("utf-8"))
            self.assertFalse(data.startswith(b"\xef\xbb\xbf"))
            self.assertNotIn(b"\r", data)
            self.assertTrue(data.endswith(b"\n"))
            self.assertNotIn(os.fsencode(self.scratch), data)
            self.assertNotIn(os.fsencode(other), data)
            self.assertNotRegex(data, rb"\d{4}-\d{2}-\d{2}")
            self.assertTrue(all(line == line.rstrip() for line in data.splitlines()))
            self.assertEqual(self.cli("inspect", same.name, cwd=other), self.cli("inspect", self.source.name))


class PublicationTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="spi publication ")
        self.addCleanup(self.directory.cleanup)
        self.scratch = Path(self.directory.name)
        self.source = self.scratch / "input.json"
        self.source.write_bytes(REFERENCE.read_bytes())
        self.output = self.scratch / "output.vhd"

    def entries(self):
        return sorted(path.name for path in self.scratch.iterdir())

    def race(self, competitor):
        """Create a competing output after staging, immediately before publication."""
        stage = gen_spi_config.stage_output

        def stage_then_race(*args):
            temporary = stage(*args)
            competitor(self.output)
            return temporary
        return patch("gen_spi_config.stage_output", side_effect=stage_then_race)

    def assert_publication_error(self, detail, force=False):
        with self.assertRaises(ConfigError) as failure:
            write_output(self.source, self.output, GOLDEN, force=force)
        self.assertEqual(failure.exception.category, "output file error")
        self.assertIn(detail, str(failure.exception))
        self.assertEqual(failure.exception.warnings, ())
        return str(failure.exception)

    def fail_temporary_unlink(self):
        unlink = Path.unlink

        def failing_unlink(path, missing_ok=False):
            if path.name.startswith(".spi-"):
                raise PermissionError(errno.EACCES, "simulated cleanup failure")
            return unlink(path, missing_ok=missing_ok)
        return patch.object(Path, "unlink", failing_unlink)

    def remove_leftover(self, warnings):
        leftovers = [path for path in self.scratch.iterdir() if path.name.startswith(".spi-")]
        self.assertEqual(len(leftovers), 1)
        self.assertEqual(warnings, (
            f"warning: output file cleanup: {ascii(leftovers[0].name)}: "
            "unable to remove temporary file ([Errno 13] simulated cleanup failure)",
        ))
        leftovers[0].unlink()

    def test_race_different_output_is_not_replaced(self):
        inodes = []

        def different(path):
            path.write_bytes(b"competing package")
            inodes.append(path.stat().st_ino)
        with self.race(different):
            self.assert_publication_error("a different output appeared during generation and was not replaced")
        self.assertEqual(self.output.read_bytes(), b"competing package")
        self.assertEqual(self.output.stat().st_ino, inodes[0])
        self.assertEqual(self.entries(), ["input.json", "output.vhd"])

    def test_race_identical_output_is_kept(self):
        inodes = []

        def identical(path):
            path.write_bytes(GOLDEN.encode("utf-8"))
            inodes.append(path.stat().st_ino)
        with self.race(identical):
            self.assertEqual(write_output(self.source, self.output, GOLDEN, force=False), Publication("Unchanged"))
        self.assertEqual(self.output.stat().st_ino, inodes[0])
        self.assertEqual(self.entries(), ["input.json", "output.vhd"])

    def assert_race_invalid_outputs_are_rejected(self, force):
        target = self.scratch / "target.vhd"
        target.write_bytes(GOLDEN.encode("utf-8"))
        competitors = [
            ("directory", Path.mkdir, "output must be a regular file"),
            ("input hard link", lambda path: os.link(self.source, path), "output refers to the input JSON file"),
        ]
        try:
            (self.scratch / "probe link").symlink_to(target.name)
            (self.scratch / "probe link").unlink()
            # An identical target must not be accepted through an unexpected link.
            competitors.append(("symbolic link", lambda path: path.symlink_to(target.name), "not a symbolic link"))
        except OSError:
            pass  # Windows without the symbolic-link privilege.
        if hasattr(os, "mkfifo"):
            competitors.append(("FIFO", os.mkfifo, "output must be a regular file"))
        for label, competitor, detail in competitors:
            with self.subTest(competitor=label):
                if force:
                    self.output.write_bytes(b"original")
                raced = []

                def substitute(path):
                    if force:
                        path.unlink()
                    competitor(path)
                    raced.append(path.lstat())

                with self.race(substitute):
                    self.assert_publication_error(detail, force=force)
                after = self.output.lstat()
                self.assertTrue(os.path.samestat(raced[0], after))
                self.assertEqual(after.st_mode, raced[0].st_mode)
                self.assertEqual(self.source.read_bytes(), REFERENCE.read_bytes())
                self.assertEqual(target.read_bytes(), GOLDEN.encode("utf-8"))
                self.assertEqual(self.entries(), ["input.json", "output.vhd", "target.vhd"])
                if self.output.is_dir() and not self.output.is_symlink():
                    self.output.rmdir()
                else:
                    self.output.unlink()

    def test_race_invalid_outputs_are_rejected(self):
        self.assert_race_invalid_outputs_are_rejected(force=False)

    def test_force_rejects_unsafe_destination_substitutions(self):
        self.assert_race_invalid_outputs_are_rejected(force=True)

    def forbid_output_reads(self):
        @contextlib.contextmanager
        def guarded_open(descriptor, mode):
            with open(descriptor, mode) as stream:
                with patch.object(stream, "read", side_effect=AssertionError("read an unverified output descriptor")):
                    yield stream

        return patch.object(gen_spi_config, "open", guarded_open, create=True)

    def test_opened_nonregular_output_with_matching_identity_is_rejected(self):
        self.output.write_bytes(b"original")
        before = self.output.lstat()
        opened = os.stat_result((stat.S_IFIFO | stat.S_IMODE(before.st_mode), *before[1:]))
        self.assertTrue(os.path.samestat(before, opened))

        with patch.object(os, "fstat", return_value=opened), self.forbid_output_reads():
            self.assert_publication_error("output must be a regular file", force=True)
        self.assertEqual(self.output.read_bytes(), b"original")
        self.assertTrue(os.path.samestat(before, self.output.lstat()))
        self.assertEqual(self.entries(), ["input.json", "output.vhd"])

    def test_rejects_path_substitutions_detected_after_open(self):
        self.output.write_bytes(b"original")
        before = self.output.lstat()
        other = self.scratch / "other.vhd"
        other.write_bytes(b"other")
        input_identity = self.source.stat()
        # Simulate seeing a symlink after opening the original file, without needing symlink privileges.
        symlink = os.stat_result((stat.S_IFLNK, *before[1:]))
        for label, after, detail in (
            ("different regular file", other.lstat(), "changed during inspection"),
            ("missing path", FileNotFoundError(), "changed during inspection"),
            ("input alias", input_identity, "refers to the input JSON file"),
            ("symlink", symlink, "not a symbolic link"),
        ):
            with self.subTest(substitution=label):
                with patch.object(os, "lstat", side_effect=[before, after]), self.forbid_output_reads():
                    with self.assertRaisesRegex(ConfigError, detail):
                        gen_spi_config.read_existing(self.output, input_identity, 16, ascii(self.output.name))
        self.assertEqual(self.output.read_bytes(), b"original")

    def test_hard_link_failure_diagnostics(self):
        unsupported = "the filesystem does not support the hard link"
        for number, detail in (
            (errno.ENOTSUP, unsupported),
            (errno.EPERM, "the filesystem may not support hard links, or linking is not permitted here"),
            (errno.EACCES, "the filesystem may not support hard links, or linking is not permitted here"),
            (errno.EIO, "the hard link used for atomic no-overwrite publication could not be created"),
        ):
            with self.subTest(errno=errno.errorcode[number]):
                with patch.object(Path, "hardlink_to", side_effect=OSError(number, os.strerror(number))):
                    message = self.assert_publication_error(detail)
                self.assertIn(f"([Errno {number}] {os.strerror(number)}); the output was not written.", message)
                self.assertIn("--force publishes by atomic replacement instead", message)
                if number != errno.ENOTSUP:
                    self.assertNotIn(unsupported, message)
                self.assertEqual(self.entries(), ["input.json"])

    def test_cleanup_failure_after_publication_failure_keeps_primary_error(self):
        self.output.write_bytes(b"original")
        failure = PermissionError(errno.EACCES, "simulated publication failure")
        with self.fail_temporary_unlink(), patch.object(Path, "replace", side_effect=failure):
            with self.assertRaises(ConfigError) as raised:
                write_output(self.source, self.output, GOLDEN, force=True)
        self.assertEqual(str(raised.exception), "output file error: 'output.vhd': simulated publication failure")
        self.assertEqual(self.output.read_bytes(), b"original")
        self.remove_leftover(raised.exception.warnings)

    def test_cleanup_failure_after_publication_reports_success(self):
        with self.fail_temporary_unlink():
            publication = write_output(self.source, self.output, GOLDEN, force=False)
        self.assertEqual(publication.status, "Generated")
        self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))
        self.remove_leftover(publication.warnings)

    def test_cleanup_failure_after_identical_race_reports_unchanged(self):
        with self.fail_temporary_unlink(), self.race(lambda path: path.write_bytes(GOLDEN.encode("utf-8"))):
            publication = write_output(self.source, self.output, GOLDEN, force=False)
        self.assertEqual(publication.status, "Unchanged")
        self.remove_leftover(publication.warnings)

    def run_main(self, *args):
        stdout, stderr = io.StringIO(), io.StringIO()
        with patch.object(sys, "argv", ["gen_spi_config.py", *map(str, args)]):
            with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                status = main()
        return status, stdout.getvalue(), stderr.getvalue().splitlines()

    def test_cli_reports_cleanup_warnings_separately(self):
        args = ("generate", self.source, "--output", self.output)
        with self.fail_temporary_unlink():
            status, stdout, stderr = self.run_main(*args)
        self.assertEqual((status, stdout), (0, "Generated board_config_pkg at 'output.vhd'\n"))
        self.assertEqual(len(stderr), 1)
        self.assertTrue(stderr[0].startswith("warning: output file cleanup: '.spi-"))
        self.remove_leftover(tuple(stderr))

        self.output.write_bytes(b"original")
        failure = PermissionError(errno.EACCES, "simulated publication failure")
        with self.fail_temporary_unlink(), patch.object(Path, "replace", side_effect=failure):
            status, stdout, stderr = self.run_main(*args, "--force")
        self.assertEqual((status, stdout), (1, ""))
        self.assertEqual(stderr[0], "output file error: 'output.vhd': simulated publication failure")
        self.remove_leftover(tuple(stderr[1:]))


@unittest.skipUnless(os.name == "posix", "POSIX permission bits")
class PermissionTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="spi permissions ")
        self.addCleanup(self.directory.cleanup)
        self.output = Path(self.directory.name) / "output.vhd"

    def generate(self, umask, *extra):
        result = subprocess.run(
            [sys.executable, str(SCRIPT), "generate", str(REFERENCE), "--output", str(self.output), *extra],
            preexec_fn=lambda: os.umask(umask), capture_output=True, encoding="utf-8", timeout=15, check=False,
        )
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        return result.stdout.split()[0]

    def mode(self):
        return stat.S_IMODE(self.output.lstat().st_mode)

    def test_new_output_uses_umask(self):
        for umask, mode in ((0o022, 0o644), (0o002, 0o664), (0o077, 0o600)):
            with self.subTest(umask=oct(umask)):
                self.assertEqual(self.generate(umask), "Generated")
                self.assertEqual(self.mode(), mode)
                self.output.unlink()

    def test_forced_replacement_preserves_read_write_bits(self):
        for before, after in ((0o644, 0o644), (0o664, 0o664), (0o640, 0o640), (0o755, 0o644)):
            with self.subTest(mode=oct(before)):
                self.output.write_bytes(b"different")
                self.output.chmod(before)
                # The restrictive umask shows that the mode comes from the replaced file.
                self.assertEqual(self.generate(0o077, "--force"), "Generated")
                self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))
                self.assertEqual(self.mode(), after)
                self.output.unlink()

    def test_forced_replacement_staging_mode_at_creation(self):
        probe = textwrap.dedent("""\
            import os
            import stat
            from unittest.mock import patch
            from gen_spi_config import main

            original_open = os.open

            def inspect_creation(path, flags, *args):
                descriptor = original_open(path, flags, *args)
                if flags & os.O_CREAT:
                    status = os.fstat(descriptor)
                    print(f"{stat.S_IMODE(status.st_mode):04o} {status.st_size}")
                return descriptor

            with patch.object(os, "open", inspect_creation):
                raise SystemExit(main())
            """)
        for mode, umask in ((0o600, 0o022), (0o640, 0o022), (0o644, 0o077)):
            with self.subTest(mode=oct(mode), umask=oct(umask)):
                self.output.write_bytes(b"different")
                self.output.chmod(mode)
                result = subprocess.run(
                    [sys.executable, "-B", "-c", probe, "generate", str(REFERENCE),
                     "--output", str(self.output), "--force"],
                    cwd=SCRIPT.parent, umask=umask, capture_output=True, encoding="utf-8", timeout=15, check=False,
                )
                self.assertEqual((result.returncode, result.stderr), (0, ""))
                staged, published = result.stdout.splitlines()
                staged_mode, staged_size = staged.split()
                self.assertEqual(staged_size, "0")
                allowed_mode = mode & ~umask
                self.assertEqual(int(staged_mode, 8) & ~allowed_mode, 0,
                                 f"staging mode {staged_mode} exceeds {allowed_mode:04o}")
                self.assertTrue(published.startswith("Generated "))
                self.assertEqual(self.mode(), mode)
                self.assertEqual(self.output.read_bytes(), GOLDEN.encode("utf-8"))

    def test_identical_output_is_untouched(self):
        self.output.write_bytes(GOLDEN.encode("utf-8"))
        self.output.chmod(0o640)
        os.utime(self.output, ns=(1_000_000_000_000_000_000, 1_000_000_000_000_000_000))
        before = self.output.lstat()
        for extra in ((), ("--force",)):
            with self.subTest(arguments=extra):
                self.assertEqual(self.generate(0o022, *extra), "Unchanged")
                after = self.output.lstat()
                self.assertEqual((after.st_ino, after.st_mode, after.st_mtime_ns),
                                 (before.st_ino, before.st_mode, before.st_mtime_ns))


if __name__ == "__main__":
    unittest.main()

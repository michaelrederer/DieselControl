from __future__ import annotations

from dataclasses import dataclass
from typing import Optional

SERVICE_UUID = "0000ffe0-0000-1000-8000-00805f9b34fb"
CHARACTERISTIC_UUID = "0000ffe1-0000-1000-8000-00805f9b34fb"

SERVICE_UUID_ALT = "0000fff0-0000-1000-8000-00805f9b34fb"
CHARACTERISTIC_UUID_ALT = "0000fff1-0000-1000-8000-00805f9b34fb"

PROTOCOL_HEADER_AA55 = 0xAA55
PROTOCOL_HEADER_AA66 = 0xAA66

ENCRYPTION_KEY = [112, 97, 115, 115, 119, 111, 114, 100]

RUNNING_MODE_MANUAL = 0
RUNNING_MODE_LEVEL = 1
RUNNING_MODE_TEMPERATURE = 2


@dataclass
class HeaterStatus:
    running_state: int
    error_code: int
    running_step: int
    altitude: float
    running_mode: int
    set_level: Optional[int]
    set_temp: Optional[int]
    supply_voltage: Optional[float]
    case_temperature: Optional[float]
    cab_temperature: Optional[float]
    protocol: str

    def to_dict(self) -> dict:
        return {
            "running_state": self.running_state,
            "error_code": self.error_code,
            "running_step": self.running_step,
            "altitude": self.altitude,
            "running_mode": self.running_mode,
            "set_level": self.set_level,
            "set_temp": self.set_temp,
            "supply_voltage": self.supply_voltage,
            "case_temperature": self.case_temperature,
            "cab_temperature": self.cab_temperature,
            "protocol": self.protocol,
        }


def _u8_to_number(value: int) -> int:
    return (value + 256) if value < 0 else value


def _unsign_to_sign(value: int) -> int:
    if value > 32767.5:
        value = value | -65536
    return value


def _decrypt_data(data: bytes) -> bytearray:
    decrypted = bytearray(data)
    for block in range(6):
        base = 8 * block
        for i in range(8):
            idx = base + i
            if idx < len(decrypted):
                decrypted[idx] = ENCRYPTION_KEY[i] ^ decrypted[idx]
    return decrypted


def parse_response(data: bytes) -> Optional[HeaterStatus]:
    if len(data) < 17:
        return None

    header = (_u8_to_number(data[0]) << 8) | _u8_to_number(data[1])

    if len(data) == 20 and header == PROTOCOL_HEADER_AA55:
        return _parse_aa55(data)
    if len(data) == 20 and header == PROTOCOL_HEADER_AA66:
        return _parse_aa66(data)
    if len(data) == 48:
        decrypted = _decrypt_data(data)
        header = (_u8_to_number(decrypted[0]) << 8) | _u8_to_number(decrypted[1])
        if header == PROTOCOL_HEADER_AA55:
            return _parse_aa55_encrypted(decrypted)
        if header == PROTOCOL_HEADER_AA66:
            return _parse_aa66_encrypted(decrypted)
    return None


def _parse_aa55(data: bytes) -> HeaterStatus:
    running_mode = _u8_to_number(data[8])
    set_level = None
    set_temp = None

    if running_mode == RUNNING_MODE_LEVEL:
        set_level = _u8_to_number(data[9])
    elif running_mode == RUNNING_MODE_TEMPERATURE:
        set_temp = _u8_to_number(data[9])

    if running_mode in (RUNNING_MODE_LEVEL, RUNNING_MODE_MANUAL):
        set_level = _u8_to_number(data[10]) + 1

    supply_voltage = (256 * _u8_to_number(data[12]) + _u8_to_number(data[11])) / 10
    case_temperature = _unsign_to_sign(256 * data[14] + data[13])
    cab_temperature = _unsign_to_sign(256 * data[16] + data[15])

    return HeaterStatus(
        running_state=_u8_to_number(data[3]),
        error_code=_u8_to_number(data[4]),
        running_step=_u8_to_number(data[5]),
        altitude=_u8_to_number(data[6]) + 256 * _u8_to_number(data[7]),
        running_mode=running_mode,
        set_level=set_level,
        set_temp=set_temp,
        supply_voltage=supply_voltage,
        case_temperature=case_temperature,
        cab_temperature=cab_temperature,
        protocol="aa55",
    )


def _parse_aa66(data: bytes) -> HeaterStatus:
    running_mode = _u8_to_number(data[8])
    set_level = None
    set_temp = None

    if running_mode == RUNNING_MODE_LEVEL:
        set_level = max(1, min(10, _u8_to_number(data[9])))
    elif running_mode == RUNNING_MODE_TEMPERATURE:
        set_temp = max(8, min(36, _u8_to_number(data[9])))

    voltage_raw = _u8_to_number(data[11]) | (_u8_to_number(data[12]) << 8)
    supply_voltage = voltage_raw / 10.0
    case_temp_raw = _u8_to_number(data[13]) | (_u8_to_number(data[14]) << 8)
    case_temperature = case_temp_raw / 10.0
    cab_temperature = _u8_to_number(data[15])

    return HeaterStatus(
        running_state=_u8_to_number(data[3]),
        error_code=_u8_to_number(data[4]),
        running_step=_u8_to_number(data[5]),
        altitude=_u8_to_number(data[6]),
        running_mode=running_mode,
        set_level=set_level,
        set_temp=set_temp,
        supply_voltage=supply_voltage,
        case_temperature=case_temperature,
        cab_temperature=cab_temperature,
        protocol="aa66",
    )


def _parse_aa55_encrypted(data: bytes) -> HeaterStatus:
    return HeaterStatus(
        running_state=_u8_to_number(data[3]),
        error_code=_u8_to_number(data[4]),
        running_step=_u8_to_number(data[5]),
        altitude=(_u8_to_number(data[7]) + 256 * _u8_to_number(data[6])) / 10,
        running_mode=_u8_to_number(data[8]),
        set_level=max(1, min(10, _u8_to_number(data[10]))),
        set_temp=max(8, min(36, _u8_to_number(data[9]))),
        supply_voltage=(256 * data[11] + data[12]) / 10,
        case_temperature=_unsign_to_sign(256 * data[13] + data[14]),
        cab_temperature=_unsign_to_sign(256 * data[32] + data[33]) / 10,
        protocol="aa55-encrypted",
    )


def _parse_aa66_encrypted(data: bytes) -> HeaterStatus:
    return HeaterStatus(
        running_state=_u8_to_number(data[3]),
        error_code=_u8_to_number(data[35]),
        running_step=_u8_to_number(data[5]),
        altitude=(_u8_to_number(data[7]) + 256 * _u8_to_number(data[6])) / 10,
        running_mode=_u8_to_number(data[8]),
        set_level=max(1, min(10, _u8_to_number(data[10]))),
        set_temp=max(8, min(36, _u8_to_number(data[9]))),
        supply_voltage=(256 * data[11] + data[12]) / 10,
        case_temperature=_unsign_to_sign(256 * data[13] + data[14]),
        cab_temperature=_unsign_to_sign(256 * data[32] + data[33]) / 10,
        protocol="aa66-encrypted",
    )

from __future__ import annotations

import asyncio
from typing import Optional

from bleak import BleakClient

from .protocol import (
    CHARACTERISTIC_UUID,
    SERVICE_UUID,
    HeaterStatus,
    parse_response,
)


class VevorHeaterClient:
    def __init__(
        self,
        address: str,
        passkey: int = 1234,
        service_uuid: str = SERVICE_UUID,
        characteristic_uuid: str = CHARACTERISTIC_UUID,
    ) -> None:
        self.address = address
        self.passkey = passkey
        self.service_uuid = service_uuid
        self.characteristic_uuid = characteristic_uuid
        self._client: Optional[BleakClient] = None
        self._last_notification: Optional[bytes] = None
        self._notify_event = asyncio.Event()

    async def connect(self) -> None:
        if self._client and self._client.is_connected:
            return
        self._client = BleakClient(self.address)
        await self._client.connect()
        await self._client.start_notify(
            self.characteristic_uuid, self._notification_handler
        )

    async def disconnect(self) -> None:
        if not self._client:
            return
        if self._client.is_connected:
            try:
                await self._client.stop_notify(self.characteristic_uuid)
            finally:
                await self._client.disconnect()
        self._client = None

    async def get_status(self, timeout: float = 2.0) -> Optional[HeaterStatus]:
        data = await self._send_command(1, 0, 85, timeout)
        if not data:
            return None
        return parse_response(data)

    async def start(self, timeout: float = 2.0) -> bool:
        return await self._send_command(3, 1, 85, timeout) is not None

    async def stop(self, timeout: float = 2.0) -> bool:
        return await self._send_command(3, 0, 85, timeout) is not None

    async def set_level(self, level: int, timeout: float = 2.0) -> bool:
        level = max(1, min(10, level))
        return await self._send_command(4, level, 85, timeout) is not None

    async def set_temperature(self, temperature: int, timeout: float = 2.0) -> bool:
        temperature = max(8, min(36, temperature))
        return await self._send_command(4, temperature, 85, timeout) is not None

    async def set_mode(self, mode: int, timeout: float = 2.0) -> bool:
        if mode not in (0, 1, 2):
            raise ValueError("mode must be 0 (manual), 1 (level), or 2 (temperature)")
        return await self._send_command(2, mode, 85, timeout) is not None

    async def _send_command(
        self, command: int, argument: int, n: int, timeout: float
    ) -> Optional[bytes]:
        if not self._client or not self._client.is_connected:
            raise RuntimeError("Not connected to heater")

        packet = bytearray([0xAA, n % 256, 0, 0, 0, 0, 0, 0])
        if n == 136:
            packet[2] = 0
            packet[3] = 0
        else:
            packet[2] = self.passkey // 100
            packet[3] = self.passkey % 100
        packet[4] = command % 256
        packet[5] = argument % 256
        packet[6] = argument // 256
        packet[7] = (packet[2] + packet[3] + packet[4] + packet[5] + packet[6]) % 256

        self._last_notification = None
        self._notify_event.clear()
        await self._client.write_gatt_char(self.characteristic_uuid, packet)

        try:
            await asyncio.wait_for(self._notify_event.wait(), timeout=timeout)
        except asyncio.TimeoutError:
            return None
        return self._last_notification

    def _notification_handler(self, _sender: int, data: bytearray) -> None:
        self._last_notification = bytes(data)
        self._notify_event.set()

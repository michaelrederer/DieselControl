from __future__ import annotations

import argparse
import asyncio
import json
import sys

from bleak import BleakScanner

from .client import VevorHeaterClient
from .protocol import SERVICE_UUID


def _parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="vevor-ble")
    sub = parser.add_subparsers(dest="command", required=True)

    sub.add_parser("scan", help="Scan for nearby BLE devices")

    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--address", required=True, help="BLE MAC address")
    common.add_argument("--passkey", type=int, default=1234, help="Passkey")
    common.add_argument("--timeout", type=float, default=2.0, help="Timeout in seconds")

    sub.add_parser("status", parents=[common], help="Read heater status")
    sub.add_parser("start", parents=[common], help="Start heater")
    sub.add_parser("stop", parents=[common], help="Stop heater")

    mode = sub.add_parser("mode", parents=[common], help="Set running mode")
    mode.add_argument("--mode", choices=["manual", "level", "temperature"], required=True)

    level = sub.add_parser("level", parents=[common], help="Set power level (1-10)")
    level.add_argument("--value", type=int, required=True)

    temp = sub.add_parser("temperature", parents=[common], help="Set target temperature (8-36)")
    temp.add_argument("--value", type=int, required=True)

    return parser.parse_args()


async def _cmd_scan() -> int:
    devices = await BleakScanner.discover(timeout=8.0, return_adv=True)
    results = []
    for address, (device, adv) in devices.items():
        results.append(
            {
                "address": address,
                "name": device.name or "",
                "rssi": adv.rssi,
                "services": list(adv.service_uuids or []),
                "vevor_hint": SERVICE_UUID.lower() in [s.lower() for s in adv.service_uuids or []],
            }
        )
    print(json.dumps(results, indent=2, sort_keys=True))
    return 0


async def _run_with_client(args: argparse.Namespace) -> int:
    client = VevorHeaterClient(args.address, passkey=args.passkey)
    await client.connect()
    try:
        if args.command == "status":
            status = await client.get_status(timeout=args.timeout)
            if not status:
                print("No response", file=sys.stderr)
                return 2
            print(json.dumps(status.to_dict(), indent=2, sort_keys=True))
            return 0
        if args.command == "start":
            ok = await client.start(timeout=args.timeout)
            return 0 if ok else 2
        if args.command == "stop":
            ok = await client.stop(timeout=args.timeout)
            return 0 if ok else 2
        if args.command == "mode":
            mode_map = {"manual": 0, "level": 1, "temperature": 2}
            ok = await client.set_mode(mode_map[args.mode], timeout=args.timeout)
            return 0 if ok else 2
        if args.command == "level":
            ok = await client.set_level(args.value, timeout=args.timeout)
            return 0 if ok else 2
        if args.command == "temperature":
            ok = await client.set_temperature(args.value, timeout=args.timeout)
            return 0 if ok else 2
    finally:
        await client.disconnect()
    return 1


def main() -> None:
    args = _parse_args()
    if args.command == "scan":
        exit_code = asyncio.run(_cmd_scan())
    else:
        exit_code = asyncio.run(_run_with_client(args))
    raise SystemExit(exit_code)


if __name__ == "__main__":
    main()

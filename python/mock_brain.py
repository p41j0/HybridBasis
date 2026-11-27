#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
mock_brain.py — Python mock "brain" untuk uji EXTERNAL BRAIN EA v1.38 (Fase 3a / I-6).

Peran (sesuai SPEK_Fase3a_v1.38_ExternalBrain_dan_DataFeeder.md §4/§6/§9):
  * Klien named-pipe EXT  : \\\\.\\pipe\\MQL5_HB3_<key>_<M|O>_EXT  (packet v4, 160 byte)
  * Penulis heartbeat     : <files-dir>\\HB_Bridge\\hb.txt  ("HBHBT|<uptime_ms>|<status>|<model_ver>")
  * Pembaca state         : <files-dir>\\HB_Bridge\\state_<role>.csv (baris terakhir)

Untuk UJI R2–R8 (regression checklist spek §9) di akun DEMO. BUKAN untuk trading live.

Packet v4 160 byte — byte 0-87 identik layout v3 EA, field brain mulai offset 88:
  0  MAGIC uint32 (0x48423354)   4 VERSION uint16 (=4)   6 CMD uint16
  8  SEQ uint32                 12 ISSELL uint32        16 LOT_MAIN double
  24 LOT_OVER double            32 RETCODE uint32       36 STATE uint32
  40..63 TICKVAL/TICKSIZE/CONTSIZE double x3 (reserved)
  64 SENTMS uint64              72 SESSION uint64       80 TXID uint64
  88 MAGIC52 uint64             96 CONFIDENCE double   104 REGIME uint32
  108 BRAIN_STATUS uint32      112 MODEL_VER uint32    116 HB_TS_MS uint64
  124 EXEC_VER uint32          128 REASON uint32       132..159 reserved

Ketergantungan: pywin32 (pip install pywin32). Uptime domain = GetTickCount64
(sama dgn EA di PC yang sama) → umur heartbeat valid walau proses restart.

Contoh:
  python mock_brain.py selftest
  python mock_brain.py ping
  python mock_brain.py open --side sell --lot-main 0.01
  python mock_brain.py close --side sell
  python mock_brain.py hb --duration 60            # tulis HB 60 dtk lalu berhenti (uji R5)
  python mock_brain.py monitor                     # HB otomatis + prompt interaktif
  python mock_brain.py test                        # R3: PING→OPEN→CLOSE
"""

import argparse
import glob
import json
import os
import struct
import sys
import threading
import time

try:
    import win32file
    import win32pipe
    import pywintypes
except ImportError:
    print("❌ pywin32 belum terinstall: pip install pywin32")
    sys.exit(1)

# ------------------------------------------------------------------
# Konstanta protokol (harus identik dgn EA v1.38, spek §4.2)
# ------------------------------------------------------------------
MAGIC       = 0x48423354            # "HB3T"
MAGIC_BYTES = struct.pack("<I", MAGIC)
VERSION     = 4
PKT_BYTES   = 160

CMD_OPEN, CMD_CLOSE, CMD_ACK, CMD_SPEC, CMD_PING, CMD_STATE, CMD_HEARTBEAT, CMD_REGIME = range(8)
CMD_NAME = {CMD_OPEN: "OPEN", CMD_CLOSE: "CLOSE", CMD_ACK: "ACK", CMD_PING: "PING",
            CMD_SPEC: "SPEC", CMD_STATE: "STATE", CMD_HEARTBEAT: "HEARTBEAT", CMD_REGIME: "REGIME"}

REASON_NAME = {0: "NONE", 1: "MR", 2: "AGG", 3: "LIQ", 4: "PRICEMODE",
               5: "SEQ", 6: "STATE", 7: "LOT", 8: "HBSTALE", 9: "PIPE",
               10: "EXEC"}   # v1.38.1 (exec_ver=139): kegagalan eksekusi broker
RETCODE_NAME = {10004: "REQUOTE", 10006: "REJECT", 10008: "PLACED", 10009: "DONE",
                10010: "DONE_PARTIAL", 10011: "ERROR", 10012: "TIMEOUT", 10013: "INVALID"}
STATE_NAME   = {0: "FLAT", 1: "POS_SELL", 2: "POS_BUY"}
BSTATUS_NAME = {0: "OK", 1: "DEGRADED", 2: "STARTING", 3: "SHUTDOWN", 4: "PANIC"}
REGIME_NAME  = {0: "mean_revert", 1: "trend_up", 2: "trend_down", 3: "volatile", 4: "stable_flat"}

# Data-folder terminal default (terminal dgn data folder 776D2ACD...); override --files-dir
DEFAULT_FILES_DIR = r"C:\Users\p41j0\AppData\Roaming\MetaQuotes\Terminal\776D2ACDFA4F66FAF3C8985F75FA9FF6\MQL5\Files"
PIPE_FMT = "\\\\.\\pipe\\MQL5_HB3_{key}_{role}_EXT"


def uptime_ms() -> int:
    """Uptime mesin ms — SAMA dgn GetTickCount64() EA (PC yang sama)."""
    import ctypes
    k = ctypes.windll.kernel32
    k.GetTickCount64.restype = ctypes.c_ulonglong
    return int(k.GetTickCount64())


def bridge_dir(files_dir: str) -> str:
    return os.path.join(files_dir, "HB_Bridge")


def pipe_name(args) -> str:
    return PIPE_FMT.format(key=args.key, role=args.role)


# ------------------------------------------------------------------
# Packet v4: build / parse (offset persis spek §4.2)
# ------------------------------------------------------------------
def build_packet(cmd: int, seq: int, is_sell: int = 0, lot_main: float = 0.0,
                 lot_over: float = 0.0, session: int = 0, txid: int = 0,
                 magic52: int = 0, conf: float = 0.0, regime: int = 0,
                 brain_status: int = 0, model_ver: int = 1) -> bytes:
    b = bytearray(PKT_BYTES)
    struct.pack_into("<IHH", b, 0, MAGIC, VERSION, cmd)
    struct.pack_into("<I",  b, 8,  seq & 0xFFFFFFFF)
    struct.pack_into("<I",  b, 12, is_sell)
    struct.pack_into("<d",  b, 16, lot_main)
    struct.pack_into("<d",  b, 24, lot_over)
    # 32 RETCODE / 36 STATE / 40..63 TICKVAL-TICKSIZE-CONTSIZE → 0 (reserved)
    struct.pack_into("<QQQ", b, 64, uptime_ms(), session & 0xFFFFFFFFFFFFFFFF, txid & 0xFFFFFFFFFFFFFFFF)
    struct.pack_into("<Q",  b, 88, magic52 & 0xFFFFFFFFFFFFFFFF)
    struct.pack_into("<d",  b, 96, conf)
    struct.pack_into("<III", b, 104, regime, brain_status, model_ver)
    struct.pack_into("<Q",  b, 116, uptime_ms())
    struct.pack_into("<I",  b, 124, 0)     # EXEC_VER diisi EA pada ACK; brain kirim 0
    struct.pack_into("<I",  b, 128, 0)     # REASON
    return bytes(b)


def parse_packet(b: bytes) -> dict:
    if len(b) < PKT_BYTES:
        raise ValueError(f"packet pendek: {len(b)}/{PKT_BYTES} byte")
    d = {}
    d["magic"], d["version"], d["cmd"], d["seq"] = struct.unpack_from("<IHHI", b, 0)
    (d["issell"],)   = struct.unpack_from("<I",  b, 12)
    d["lot_main"], d["lot_over"] = struct.unpack_from("<dd", b, 16)
    d["retcode"], d["state"] = struct.unpack_from("<II", b, 32)
    d["sentms"], d["session"], d["txid"] = struct.unpack_from("<QQQ", b, 64)
    (d["magic52"],)  = struct.unpack_from("<Q",  b, 88)
    (d["conf"],)     = struct.unpack_from("<d",  b, 96)
    d["regime"], d["brain_status"], d["model_ver"] = struct.unpack_from("<III", b, 104)
    (d["hbts"],)     = struct.unpack_from("<Q",  b, 116)
    (d["exec_ver"],) = struct.unpack_from("<I",  b, 124)
    (d["reason"],)   = struct.unpack_from("<I",  b, 128)
    return d


# ------------------------------------------------------------------
# Pipe client EXT (EA = server duplex 1 instance; brain = client)
# ------------------------------------------------------------------
class PipeClient:
    def __init__(self, name: str):
        self.name = name
        self.h = None

    def connect(self, timeout_s: float = 5.0) -> bool:
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            try:
                self.h = win32file.CreateFile(
                    self.name,
                    win32file.GENERIC_READ | win32file.GENERIC_WRITE,
                    0, None, win32file.OPEN_EXISTING, 0, None)
                return True
            except pywintypes.error:
                # 2 = pipe belum ada (EA EXT off / role salah), 231 = busy → retry
                time.sleep(0.1)
        self.h = None
        return False

    def _peek_avail(self) -> int:
        # pywin32 overload bervariasi antar versi: (hr,data,avail,left) 4-nilai,
        # (hr,avail,left) 3-nilai, atau (avail,left) 2-nilai — di SEMUA bentuk,
        # avail = elemen kedua-dari-terakhir.
        r = win32pipe.PeekNamedPipe(self.h, 0)
        avail = r[-2]
        if not isinstance(avail, int):
            raise IOError(f"PeekNamedPipe bentuk tak dikenal: {r!r}")
        return avail

    def send(self, pkt: bytes) -> None:
        res = win32file.WriteFile(self.h, pkt)
        n = res[1] if isinstance(res, tuple) else res
        if n != len(pkt):
            raise IOError(f"WriteFile partial: {n}/{len(pkt)} byte")

    def _read_chunk(self, want: int) -> bytes:
        res = win32file.ReadFile(self.h, want)
        return res[1] if isinstance(res, tuple) else res

    def read_packet(self, timeout_s: float = 3.0) -> dict:
        """Baca 1 packet v4 dgn framing magic+version (resync otomatis)."""
        buf = bytearray()
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            avail = self._peek_avail()
            if avail > 0:
                buf += self._read_chunk(min(4096, avail))
                # framing
                while True:
                    idx = buf.find(MAGIC_BYTES)
                    if idx < 0:
                        if len(buf) > 3:
                            del buf[:len(buf) - 3]     # simpan ekor utk magic terbelah
                        break
                    if idx > 0:
                        del buf[:idx]
                    if len(buf) < PKT_BYTES:
                        break
                    pkt = bytes(buf[:PKT_BYTES])
                    (ver,) = struct.unpack_from("<H", pkt, 4)
                    if ver != VERSION:
                        del buf[:1]                    # magic cocok, versi salah → geser
                        continue
                    del buf[:PKT_BYTES]
                    return parse_packet(pkt)
            else:
                time.sleep(0.02)
        raise TimeoutError(f"tidak ada ACK lengkap dalam {timeout_s}s (buf={len(buf)}B)")

    def close(self) -> None:
        if self.h is not None:
            try:
                self.h.Close()
            except Exception:
                pass
            self.h = None


def _client_command(self, cmd: int, seq: int, session: int, is_sell: int = 0,
                    lot_main: float = 0.0, lot_over: float = 0.0, conf: float = 0.0,
                    regime: int = 0, magic52: int = 0, txid: int = 0,
                    ping_first: bool = False) -> dict:
    """Build + kirim packet, baca ACK. ping_first=True: PING dulu lalu cmd."""
    if ping_first:
        self.send(build_packet(CMD_PING, seq, session=session))
        self.read_packet(3.0)
    self.send(build_packet(cmd, seq, is_sell=is_sell, lot_main=lot_main,
                           lot_over=lot_over, session=session,
                           txid=txid or (int(time.time()) & 0xFFFFFFFF),
                           magic52=magic52, conf=conf, regime=regime))
    return self.read_packet(3.0)


PipeClient.command = _client_command


# ------------------------------------------------------------------
# File bridge: hb.txt / seq state / state.csv
# ------------------------------------------------------------------
def write_hb(files_dir: str, status: int = 0, model_ver: int = 1) -> None:
    """Tulis hb.txt ATOMIK (tmp + os.replace) — EA baca bebas race."""
    d = bridge_dir(files_dir)
    os.makedirs(d, exist_ok=True)
    path = os.path.join(d, "hb.txt")
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="ascii") as f:
        f.write(f"HBHBT|{uptime_ms()}|{status}|{model_ver}\n")
    os.replace(tmp, path)


def next_seq(files_dir: str, override: int = 0) -> int:
    """SEQ monotonik lintas invokasi (persist). override utk uji replay R7."""
    if override > 0:
        return override
    d = bridge_dir(files_dir)
    os.makedirs(d, exist_ok=True)
    p = os.path.join(d, "mock_brain_seq.json")
    try:
        with open(p, "r", encoding="ascii") as f:
            s = int(json.load(f).get("seq", 0))
    except Exception:
        s = 0
    s += 1
    with open(p, "w", encoding="ascii") as f:
        json.dump({"seq": s}, f)
    return s


def detect_magic(files_dir: str) -> int:
    """Auto-detect magic EA dari file state terbaru: HBState_<magic>.state."""
    cands = glob.glob(os.path.join(files_dir, "HBState_*.state"))
    if not cands:
        return 0
    cands.sort(key=os.path.getmtime, reverse=True)
    name = os.path.basename(cands[0])
    try:
        return int(name[len("HBState_"):-len(".state")])
    except ValueError:
        return 0


def read_last_state(files_dir: str, role: str) -> str:
    p = os.path.join(bridge_dir(files_dir), f"state_{role}.csv")
    if not os.path.exists(p):
        return f"(state file belum ada: {p})"
    last = ""
    with open(p, "r", encoding="ascii") as f:
        for ln in f:
            ln = ln.strip()
            if ln:
                last = ln
    return last


# ------------------------------------------------------------------
# Tampilan
# ------------------------------------------------------------------
def print_ack(d: dict) -> None:
    ret = d["retcode"]
    print(f"ACK | cmd={CMD_NAME.get(d['cmd'], d['cmd'])} seq={d['seq']} txid={d['txid']} | "
          f"ret={RETCODE_NAME.get(ret, ret)}({ret}) reason={REASON_NAME.get(d['reason'], d['reason'])} | "
          f"state={STATE_NAME.get(d['state'], d['state'])} exec_ver={d['exec_ver']} magic52={d['magic52']}")


def hexdump(pkt: bytes, limit: int = 48) -> str:
    return " ".join(f"{x:02X}" for x in pkt[:limit]) + (" ..." if len(pkt) > limit else "")


def resolve_magic(files_dir: str, override: int) -> int:
    if override > 0:
        return override
    m = detect_magic(files_dir)
    if m == 0:
        print("⚠️ Magic tidak terdeteksi (HBState_*.state tidak ada) — OPEN akan REJECT REASON=STATE "
              "bila EA punya magic berbeda. Set --magic manual.")
    else:
        print(f"ℹ️ Magic auto-detect dari state file: {m}")
    return m


# ------------------------------------------------------------------
# Sub-command
# ------------------------------------------------------------------
def cmd_ping(args) -> int:
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)} — pastikan EA v1.38 jalan dgn "
              f"InpUseExternalBrain=true dan role/key cocok (M/O).")
        return 1
    print(f"✅ connect: {cli.name}")
    ack = cli.command(CMD_PING, next_seq(args.files_dir),
                      session=args.session or uptime_ms())
    print_ack(ack)
    cli.close()
    return 0


def cmd_open(args) -> int:
    magic = resolve_magic(args.files_dir, args.magic)
    session = args.session or uptime_ms()
    #--- PING dulu (seq-nya sendiri), OPEN packet dibangun SETELAH ack PING
    #    agar seq OPEN selalu > seq PING (urutan ACK terbaca benar; terbukti
    #    2026-11-19: alokasi terbalik bikin ACK tampil seq 22-OPEN-dulu)
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)}")
        return 1
    print(f"✅ connect: {cli.name} | OPEN {args.side.upper()} lotM={args.lot_main} "
          f"lotO={args.lot_over} conf={args.conf} regime={REGIME_NAME.get(args.regime, args.regime)}")
    if not args.no_ping:
        ack = cli.command(CMD_PING, next_seq(args.files_dir), session=session)
        print_ack(ack)
    seq = next_seq(args.files_dir, args.seq)
    pkt = build_packet(CMD_OPEN, seq,
                       is_sell=1 if args.side == "sell" else 0,
                       lot_main=args.lot_main, lot_over=args.lot_over,
                       session=session, txid=int(time.time()) & 0xFFFFFFFF,
                       magic52=magic, conf=args.conf, regime=args.regime,
                       brain_status=0, model_ver=1)
    if args.dry:
        print(f"DRY {CMD_NAME[CMD_OPEN]} seq={seq}: {hexdump(pkt)}")
        cli.close()
        return 0
    cli.send(pkt)
    print_ack(cli.read_packet(args.timeout))
    cli.close()
    return 0


def cmd_close(args) -> int:
    session = args.session or uptime_ms()
    seq = next_seq(args.files_dir, args.seq)
    pkt = build_packet(CMD_CLOSE, seq,
                       is_sell=1 if args.side == "sell" else 0,
                       session=session)
    if args.dry:
        print(f"DRY {CMD_NAME[CMD_CLOSE]} seq={seq}: {hexdump(pkt)}")
        return 0
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)}")
        return 1
    print(f"✅ connect: {cli.name} | CLOSE {args.side.upper()}")
    cli.send(pkt)
    print_ack(cli.read_packet(args.timeout))
    cli.close()
    return 0


def cmd_hb(args) -> int:
    path = os.path.join(bridge_dir(args.files_dir), "hb.txt")
    print(f"🫀 Menulis HB tiap {args.interval}s → {path} "
          f"({'selamanya (Ctrl+C berhenti)' if args.duration <= 0 else f'{args.duration}s lalu BERHENTI — uji R5'})")
    end = (time.time() + args.duration) if args.duration > 0 else None
    try:
        while True:
            write_hb(args.files_dir, args.status, args.model)
            if end is not None and time.time() >= end:
                break
            time.sleep(args.interval)
    except KeyboardInterrupt:
        pass
    print("🛑 HB berhenti — EA akan: B2 STALE @InpBrainHBNoTradeSec → B3 EMERGENCY @InpBrainHBEmergencySec")
    return 0


def cmd_monitor(args) -> int:
    state = {"hb": True}
    stop = threading.Event()
    session = uptime_ms()

    def hb_loop():
        while not stop.is_set():
            if state["hb"]:
                try:
                    write_hb(args.files_dir, args.status, args.model)
                except Exception as e:
                    print(f"⚠️ HB write gagal: {e}")
            stop.wait(max(0.2, args.interval))

    threading.Thread(target=hb_loop, daemon=True).start()

    cli = PipeClient(pipe_name(args))
    if cli.connect(3.0):
        print(f"✅ PIPE EXT terhubung: {cli.name}")
    else:
        print(f"⚠️ PIPE EXT belum connect ({cli.name}) — EA EXT on? Mode HB tetap jalan.")

    print("Perintah: ping | open sell|buy [lotM [lotO]] | close sell|buy | state | hb on|off | quit")
    while True:
        try:
            line = input("brain> ").strip()
        except (EOFError, KeyboardInterrupt):
            break
        if not line:
            continue
        parts = line.split()
        c = parts[0].lower()
        try:
            if c == "quit":
                break
            elif c == "ping":
                if cli.h is None and not cli.connect(2.0):
                    print("❌ pipe belum connect"); continue
                print_ack(cli.command(CMD_PING, next_seq(args.files_dir), session=session))
            elif c == "open":
                side = parts[1].lower() if len(parts) > 1 else "sell"
                lot_m = float(parts[2]) if len(parts) > 2 else args.lot_main
                lot_o = float(parts[3]) if len(parts) > 3 else lot_m
                if side not in ("sell", "buy"):
                    print("? side harus sell/buy"); continue
                if cli.h is None and not cli.connect(2.0):
                    print("❌ pipe belum connect"); continue
                magic = resolve_magic(args.files_dir, args.magic)
                print_ack(cli.command(CMD_OPEN, next_seq(args.files_dir), session=session,
                                      is_sell=1 if side == "sell" else 0,
                                      lot_main=lot_m, lot_over=lot_o,
                                      conf=0.70, regime=0, magic52=magic, ping_first=True))
            elif c == "close":
                side = parts[1].lower() if len(parts) > 1 else "sell"
                if side not in ("sell", "buy"):
                    print("? side harus sell/buy"); continue
                if cli.h is None and not cli.connect(2.0):
                    print("❌ pipe belum connect"); continue
                print_ack(cli.command(CMD_CLOSE, next_seq(args.files_dir),
                                      session=session, is_sell=1 if side == "sell" else 0))
            elif c == "state":
                print(read_last_state(args.files_dir, args.role))
            elif c == "hb":
                state["hb"] = (parts[1].lower() == "on") if len(parts) > 1 else (not state["hb"])
                print(f"heartbeat {'ON' if state['hb'] else 'OFF'}")
            else:
                print("? perintah tak dikenal (ping/open/close/state/hb/quit)")
        except Exception as e:
            print(f"ERROR: {e}")
    stop.set()
    cli.close()
    print("monitor selesai")
    return 0


def cmd_test(args) -> int:
    """R3 otomatis: HB → tunggu FRESH → PING → OPEN → (2 dtk) → CLOSE → PASS jika semua ACK DONE.

    Heartbeat wajib: tanpa hb.txt EA tetap BM_STALE dan menolak OPEN dgn reason=HBSTALE
    (terbukti 2026-11-19). Pemulihan STALE→FRESH butuh streak 10s (anti-flap) → polling
    state file dgn timeout 20s sebelum OPEN.
    """
    magic = resolve_magic(args.files_dir, args.magic)
    session = uptime_ms()
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)} — EA v1.38 EXT on? role/key cocok?")
        return 1
    print(f"✅ connect: {cli.name} | magic52={magic}")
    is_sell = 1 if args.side == "sell" else 0

    #--- [1/5] heartbeat brain selama test + tunggu EA pulih ke FRESH + cooldown habis
    stop = threading.Event()

    def hb_loop():
        while not stop.is_set():
            try:
                write_hb(args.files_dir)
            except Exception as e:
                print(f"⚠️ HB write gagal: {e}")
            stop.wait(1.0)

    def read_mode_cooldown():
        """(mode, cooldown_left) dari baris terakhir state file; (-1,-1) bila gagal parse."""
        try:
            parts = read_last_state(args.files_dir, args.role).split(",")
            return int(parts[7]), int(parts[5])   # mode=idx7, cooldown_left=idx5
        except (ValueError, IndexError):
            return -1, -1

    threading.Thread(target=hb_loop, daemon=True).start()
    print("\n[1/5] HB mulai — tunggu EA FRESH (streak 10s) + cooldown habis...", flush=True)
    fresh = False
    deadline = time.time() + 20
    while time.time() < deadline:
        mode, _cool = read_mode_cooldown()
        if mode == 1:                       # BM_FRESH
            fresh = True
            break
        time.sleep(0.5)
    print(f"{'✅ EA FRESH' if fresh else '⚠️ belum FRESH setelah 20s — OPEN kemungkinan ditolak HBSTALE'}")

    #--- cooldown P5 = InpCooldownBars (default 3 BAR, M1 = 3 menit!) — CLOSE/EMERGENCY
    #    mengesetnya; OPEN dgn cooldown aktif → ACK STATE senyap (terbukti 23:14:51).
    cool_waited = False
    deadline = time.time() + 200
    while time.time() < deadline:
        _mode, cool = read_mode_cooldown()
        if cool == 0:
            break
        if not cool_waited:
            print(f"⏳ cooldown aktif ({cool} bar tersisa, InpCooldownBars) — menunggu...", flush=True)
            cool_waited = True
        time.sleep(2.0)

    #--- [2/5] PING (wajib utk SESSION baru)
    print("\n[2/5] PING")
    a1 = cli.command(CMD_PING, next_seq(args.files_dir), session=session)
    print_ack(a1)

    #--- [3/5] OPEN
    print(f"\n[3/5] OPEN {args.side.upper()} lot={args.lot}")
    a2 = cli.command(CMD_OPEN, next_seq(args.files_dir), session=session,
                     is_sell=is_sell, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a2)

    #--- [4/5] CLOSE — hanya bila OPEN sukses (CLOSE saat FLAT tetap set cooldown 3 bar)
    if a2["retcode"] == 10009:
        time.sleep(2)
        print(f"\n[4/5] CLOSE {args.side.upper()}")
        a3 = cli.command(CMD_CLOSE, next_seq(args.files_dir), session=session, is_sell=is_sell)
        print_ack(a3)
    else:
        a3 = {"retcode": -1}
        print("\n[4/5] CLOSE dilewati (OPEN tidak sukses — hindari cooldown baru)")

    stop.set()                              # hentikan heartbeat

    ok = (a1["retcode"] == 10009 and a2["retcode"] == 10009 and a3["retcode"] == 10009)
    print(f"\n[5/5] R3 {'✅ PASS' if ok else '❌ — cek log EA (tab Experts) untuk REASON'}")
    cli.close()
    return 0 if ok else 1


def cmd_r5(args) -> int:
    """R5 otomatis: FRESH → OPEN → HB berhenti (pipe TETAP terhubung) →
    STALE @+5s → EMERGENCY @+30s + CLOSE ALL → HB lagi → pulih FRESH (streak 10s).

    Kunci (terbukti 2026-11-19): kandidat FRESH = HB fresh DAN pipe connected.
    Proses `hb` mandiri tidak connect pipe → pemulihan EMERGENCY ditahan → OPEN
    gagal HBSTALE. Maka seluruh siklus harus jalan dalam 1 proses yang pipe-nya
    terus terbuka.
    """
    magic = resolve_magic(args.files_dir, args.magic)
    session = uptime_ms()
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)} — EA v1.38 EXT on?")
        return 1
    print(f"✅ connect: {cli.name} | magic52={magic} | role={args.role}")

    hb_on = {"v": True}
    stop = threading.Event()

    def hb_loop():
        while not stop.is_set():
            if hb_on["v"]:
                try:
                    write_hb(args.files_dir)
                except Exception as e:
                    print(f"⚠️ HB write gagal: {e}")
            stop.wait(1.0)

    def read_state():
        """(in_sell, in_buy, mode, cooldown) baris terakhir state file; (-1,-1,-1,-1) bila gagal."""
        try:
            p = read_last_state(args.files_dir, args.role).split(",")
            return int(p[1]), int(p[2]), int(p[7]), int(p[5])
        except (ValueError, IndexError):
            return -1, -1, -1, -1

    def wait_until(pred, timeout_s, label):
        """Poll state file sampai pred(mode-dll) True; return True bila tercapai."""
        deadline = time.time() + timeout_s
        while time.time() < deadline:
            if pred(read_state()):
                return True
            time.sleep(0.5)
        print(f"   ⚠️ timeout {timeout_s}s menunggu {label}")
        return False

    threading.Thread(target=hb_loop, daemon=True).start()

    #--- [1/6] HB + pipe → EA FRESH (streak 10s)
    print("\n[1/6] HB mulai (pipe terhubung) — tunggu FRESH...", flush=True)
    if not wait_until(lambda s: s[2] == 1, 25, "mode FRESH"):
        cli.close(); return 1
    print("   ✅ EA FRESH")

    #--- cooldown dari EMERGENCY/close sebelumnya harus 0 (guard senyap EXT_REASON_STATE)
    if not wait_until(lambda s: s[3] == 0, 200, "cooldown==0"):
        cli.close(); return 1

    #--- [2/6] PING + OPEN — posisi harus terbuka
    print("\n[2/6] PING + OPEN SELL", flush=True)
    a1 = cli.command(CMD_PING, next_seq(args.files_dir), session=session)
    print_ack(a1)
    a2 = cli.command(CMD_OPEN, next_seq(args.files_dir), session=session,
                     is_sell=1, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a2)
    if a2["retcode"] != 10009:
        hb_on["v"] = False
        print("\n[R5] ❌ OPEN gagal — tidak ada posisi utk diuji EMERGENCY")
        cli.close(); return 1

    #--- [3/6] posisi terbuka; HB masih jalan --hold dtk, lalu BERHENTI (pipe tetap ada)
    print(f"\n[3/6] Posisi terbuka — HB jalan {args.hold}s lagi lalu BERHENTI (pipe tetap)", flush=True)
    time.sleep(args.hold)
    hb_on["v"] = False
    t0 = time.time()

    #--- [4/6] amati STALE (mode 2) @+5s
    print("[4/6] amati transisi STALE @+5s...", flush=True)
    saw_stale = wait_until(lambda s: s[2] == 2, 20, "mode STALE")
    print(f"   {'✅ STALE teramati @+%ds' % round(time.time()-t0) if saw_stale else '❌ STALE tidak teramati'}")

    #--- [5/6] amati EMERGENCY (mode 3) @+30s + CLOSE ALL (in_sell→0)
    print("[5/6] amati EMERGENCY @+30s + CLOSE ALL...", flush=True)
    saw_emerg = wait_until(lambda s: s[2] == 3, 30, "mode EMERGENCY")
    closed = wait_until(lambda s: s[0] == 0 and s[1] == 0, 15, "posisi FLAT")
    dt = round(time.time() - t0)
    print(f"   {'✅' if saw_emerg else '❌'} EMERGENCY @+{dt}s | {'✅ CLOSE ALL (FLAT)' if closed else '❌ posisi belum FLAT'}")

    #--- [6/6] pemulihan: HB lagi → FRESH setelah streak 10s
    print("\n[6/6] HB lagi — tunggu pulih FRESH (streak 10s)...", flush=True)
    hb_on["v"] = True
    recovered = wait_until(lambda s: s[2] == 1, 30, "FRESH setelah EMERGENCY")
    print(f"   {'✅ pulih FRESH' if recovered else '❌ tidak pulih'}")

    stop.set()
    cli.close()
    ok = (a2["retcode"] == 10009 and saw_stale and saw_emerg and closed and recovered)
    print(f"\n[R5] {'✅ PASS' if ok else '❌ FAIL — cek rincian di atas + log EA'}")
    return 0 if ok else 1


def _ea_log_hits(files_dir: str, needle: str) -> list:
    """Best-effort: cari needle di log Experts hari ini + kemarin (UTF-16LE)."""
    hits = []
    try:
        mql5 = os.path.dirname(files_dir.rstrip("\\/"))
        for delta in (0, 1):                       # rollover tengah malam
            day = time.strftime("%Y%m%d", time.localtime(time.time() - delta * 86400))
            log = os.path.join(mql5, "Logs", day + ".log")
            data = open(log, "rb").read().decode("utf-16-le", errors="replace")
            hits += [l for l in data.splitlines() if needle in l]
    except Exception:
        pass
    return hits


def cmd_r67(args) -> int:
    """R6+R7 otomatis dalam 1 sesi FRESH. Urutan PENTING: R7 (seq=777) PALING AKHIR,
    karena OPEN(777) menaikkan lastSeq=777 → semua seq < 777 setelahnya jadi replay
    (terbukti 2026-11-20 00:02: R6 & CLOSE berubah jadi replay no-op).
      R6-a OPEN (seq baru)     → DONE, POS_SELL
      R6-b OPEN duplikat       → ERROR reason=STATE  (butuh InpAllowAveraging=false;
                                 bila averaging aktif → eksekusi → R6 = SKIP dgn warning)
      CLOSE                    → DONE, FLAT
      R7-a OPEN seq=777        → DONE, eksekusi
      R7-b OPEN seq=777 lagi   → REPLAY: ACK DONE tanpa eksekusi (log 'SEQ replay')
      CLOSE seq=778            → DONE, FLAT
    """
    magic = resolve_magic(args.files_dir, args.magic)
    session = uptime_ms()
    cli = PipeClient(pipe_name(args))
    if not cli.connect(5.0):
        print(f"❌ Gagal connect {pipe_name(args)}")
        return 1
    print(f"✅ connect: {cli.name} | magic52={magic}")

    stop = threading.Event()

    def hb_loop():
        while not stop.is_set():
            try:
                write_hb(args.files_dir)
            except Exception as e:
                print(f"⚠️ HB write gagal: {e}")
            stop.wait(1.0)

    def read_state():
        try:
            p = read_last_state(args.files_dir, args.role).split(",")
            return int(p[1]), int(p[2]), int(p[7]), int(p[5])
        except (ValueError, IndexError):
            return -1, -1, -1, -1

    threading.Thread(target=hb_loop, daemon=True).start()

    def wait_fresh_or_cool():
        deadline = time.time() + 230
        while time.time() < deadline:
            _, _, mode, cool = read_state()
            if mode == 1 and cool == 0:
                return True
            time.sleep(1.0)
        return False

    def close_leg(label):
        print(f"   CLOSE {label}", flush=True)
        a = cli.command(CMD_CLOSE, next_seq(args.files_dir), session=session, is_sell=1)
        print_ack(a)
        return a

    print("\n[1/7] HB (pipe terhubung) — tunggu FRESH + cooldown==0...", flush=True)
    if not wait_fresh_or_cool():
        print("   ❌ FRESH/cooldown tidak tercapai — coba lagi beberapa menit")
        stop.set(); cli.close(); return 1
    print("   ✅ FRESH + cooldown 0")
    a1 = cli.command(CMD_PING, next_seq(args.files_dir), session=session)
    print_ack(a1)

    #--- [2/7] R6-a: OPEN pertama
    print("\n[2/7] R6-a: OPEN SELL (harus eksekusi)", flush=True)
    a2 = cli.command(CMD_OPEN, next_seq(args.files_dir), session=session,
                     is_sell=1, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a2)
    r6a = a2["retcode"] == 10009

    #--- [3/7] R6-b: duplikat arah sama
    print("\n[3/7] R6-b: OPEN SELL duplikat (butuh averaging OFF → ERROR reason=STATE)", flush=True)
    a3 = cli.command(CMD_OPEN, next_seq(args.files_dir), session=session,
                     is_sell=1, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a3)
    if a3["retcode"] == 10011 and a3["reason"] == 6:
        r6, avg_note = True, "R6 ✅ (STATE, averaging off)"
        close_leg("(tutup posisi R6-a)")
    elif a3["retcode"] == 10009:
        r6, avg_note = None, ("R6 ⚠️ SKIP — averaging AKTIF (InpAllowAveraging=true), "
                              "OPEN ke-2 dieksekusi; matikan input utk uji guard STATE")
        close_leg("(tutup 2 posisi averaging)")
    else:
        r6, avg_note = False, f"R6 ❌ unexpected ret={a3['retcode']} reason={a3['reason']}"
        close_leg("(bersih-bersih)")

    #--- [4/7] R7-a: OPEN seq=777 — tunggu cooldown CLOSE R6-a habis dulu
    #    (terbukti 2026-11-20: CLOSE P5 set cooldown 3 bar → R7-a 2 dtk kemudian
    #     kena guard senyap EXT_REASON_STATE)
    print("\n[4/7] R7-a: OPEN seq=777 — tunggu cooldown habis dulu (P5, 3 bar)...", flush=True)
    deadline = time.time() + 240
    while time.time() < deadline:
        if read_state()[3] == 0:
            break
        time.sleep(2.0)
    print("   OPEN seq=777 (harus EKSEKUSI)", flush=True)
    a5 = cli.command(CMD_OPEN, 777, session=session,
                     is_sell=1, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a5)
    r7a = a5["retcode"] == 10009

    #--- [5/7] R7-b: replay seq=777
    print("\n[5/7] R7-b: OPEN seq=777 lagi (harus REPLAY — DONE tanpa eksekusi)", flush=True)
    time.sleep(1)
    a6 = cli.command(CMD_OPEN, 777, session=session,
                     is_sell=1, lot_main=args.lot, lot_over=args.lot,
                     conf=0.70, regime=0, magic52=magic)
    print_ack(a6)
    hits = _ea_log_hits(args.files_dir, "SEQ replay seq=777")
    r7b = (a6["retcode"] == 10009 and a6["reason"] == 0) and len(hits) > 0
    print(f"   log EA {'✅' if len(hits) else '❌'} 'SEQ replay seq=777' ({len(hits)}x)")

    #--- [6/7] CLOSE posisi R7 — WAJIB seq > 777 (else replay no-op; terbukti
    #    2026-11-20: CLOSE seq 39 < lastSeq 777 jadi replay, posisi ditutup
    #    EMERGENCY belakangan, bukan oleh CLOSE)
    print("\n[6/7] CLOSE posisi R7 (seq=778 > 777)", flush=True)
    a7 = cli.command(CMD_CLOSE, 778, session=session, is_sell=1)
    print_ack(a7)
    flat = False
    deadline = time.time() + 12
    while time.time() < deadline:
        if read_state()[0] == 0 and read_state()[1] == 0:
            flat = True
            break
        time.sleep(1.0)
    print(f"   {'✅ FLAT terverifikasi (state file)' if flat else '❌ posisi belum FLAT'}")

    #--- [7/7] verdict
    stop.set()
    cli.close()
    ok = (r7a and r7b and a7["retcode"] == 10009 and flat and r6 is not False and r6a)
    print(f"\n[R6+R7] {'✅ PASS' if ok else '❌ FAIL'}"
          f" | R6-a {'✅' if r6a else '❌'} {avg_note}"
          f" | R7-a {'✅' if r7a else '❌'} R7-replay {'✅' if r7b else '❌'}"
          f" CLOSE-R7 {'✅' if (a7['retcode'] == 10009 and flat) else '❌'}")
    return 0 if ok else 1


def cmd_selftest(args) -> int:
    """Self-test TANPA pipe/EA: roundtrip packet + audit offset + hb.txt roundtrip."""
    print("=== SELFTEST mock_brain (tanpa EA) ===")
    pkt = build_packet(CMD_OPEN, 42, is_sell=1, lot_main=0.01, lot_over=0.02,
                       session=777, txid=5, magic52=123456789, conf=0.75,
                       regime=3, brain_status=2, model_ver=9)
    d = parse_packet(pkt)
    checks = [
        ("len == 160",           len(pkt) == PKT_BYTES),
        ("magic",                d["magic"] == MAGIC),
        ("version == 4",         d["version"] == VERSION),
        ("cmd == OPEN",          d["cmd"] == CMD_OPEN),
        ("seq == 42",            d["seq"] == 42),
        ("issell == 1",          d["issell"] == 1),
        ("lot_main == 0.01",     abs(d["lot_main"] - 0.01) < 1e-12),
        ("lot_over == 0.02",     abs(d["lot_over"] - 0.02) < 1e-12),
        ("session == 777",       d["session"] == 777),
        ("txid == 5",            d["txid"] == 5),
        ("magic52 == 123456789", d["magic52"] == 123456789),
        ("conf == 0.75",         abs(d["conf"] - 0.75) < 1e-12),
        ("regime == 3",          d["regime"] == 3),
        ("brain_status == 2",    d["brain_status"] == 2),
        ("model_ver == 9",       d["model_ver"] == 9),
        ("exec_ver == 0",        d["exec_ver"] == 0),
        ("reason == 0",          d["reason"] == 0),
    ]
    offs = [("MAGIC", 0), ("VERSION", 4), ("CMD", 6), ("SEQ", 8), ("ISSELL", 12),
            ("LOT_MAIN", 16), ("LOT_OVER", 24), ("RETCODE", 32), ("STATE", 36),
            ("TICKVAL", 40), ("TICKSIZE", 48), ("CONTSIZE", 56), ("SENTMS", 64),
            ("SESSION", 72), ("TXID", 80), ("MAGIC52", 88), ("CONFIDENCE", 96),
            ("REGIME", 104), ("BRAIN_STATUS", 108), ("MODEL_VER", 112),
            ("HB_TS_MS", 116), ("EXEC_VER", 124), ("REASON", 128)]
    print("offset audit vs spek §4.2:")
    print("  " + " ".join(f"{n}={o}" for n, o in offs))

    import tempfile
    with tempfile.TemporaryDirectory() as td:
        write_hb(td, status=2, model_ver=17)
        with open(os.path.join(bridge_dir(td), "hb.txt"), "r", encoding="ascii") as f:
            line = f.read().strip()
        ok_hb = line.startswith("HBHBT|") and line.endswith("|2|17")
        print(f"hb.txt roundtrip: {line!r} → {'OK' if ok_hb else 'FAIL'}")
        checks.append(("hb.txt format", ok_hb))

    fails = [n for n, okv in checks if not okv]
    for n, okv in checks:
        print(f"  [{'✅' if okv else '❌'}] {n}")
    if fails:
        print(f"SELFTEST: ❌ FAIL ({len(fails)} item)")
        return 1
    print("SELFTEST: ✅ PASS (semua offset & roundtrip sesuai spek)")
    return 0


# ------------------------------------------------------------------
# argparse
# ------------------------------------------------------------------
def main() -> int:
    #--- opsi umum: default=argparse.SUPPRESS di SEMUA parser (main + sub) → nilai yang
    #    sudah di-parse sebelum subcommand TIDAK ditimpa default subparser. Pola ini
    #    tahan perubahan perilaku argparse antar versi Python (3.14 menimpa default
    #    subparser atas nilai pre-subcommand). Default sesungguhnya diisi manual di bawah.
    DEF = {"files_dir": DEFAULT_FILES_DIR, "key": "KeyEA", "role": "M",
           "timeout": 3.0, "session": 0, "dry": False}

    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--files-dir", default=argparse.SUPPRESS,
                        help="MQL5\\Files\\ terminal (default: data folder 776D2ACD)")
    common.add_argument("--key", default=argparse.SUPPRESS, help="SyncKey EA (default KeyEA)")
    common.add_argument("--role", default=argparse.SUPPRESS, choices=["M", "O"],
                        help="role EA: M=master/Main, O=slave/Overlay")
    common.add_argument("--timeout", type=float, default=argparse.SUPPRESS,
                        help="timeout baca ACK (detik)")
    common.add_argument("--session", type=int, default=argparse.SUPPRESS,
                        help="override SESSION (0=uptime saat start)")
    common.add_argument("--dry", action="store_true", default=argparse.SUPPRESS,
                        help="build packet + print hex, tanpa kirim")

    ap = argparse.ArgumentParser(
        description="mock brain uji EXTERNAL BRAIN EA v1.38 (I-6, spek SPEK_Fase3a §9)",
        parents=[common],
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Urutan uji: selftest → ping → test → monitor (pemetaan R2-R8 di README.md). "
               "Opsi umum (--files-dir/--key/--role/--timeout/--session/--dry) valid di "
               "posisi mana pun (sebelum/sesudah subcommand).")
    sub = ap.add_subparsers(dest="cmd", required=False)  # tanpa cmd -> tampil panduan, bukan error

    sub.add_parser("ping", parents=[common], help="handshake PING → ACK")
    sp = sub.add_parser("open", parents=[common], help="kirim OPEN (auto-PING kecuali --no-ping)")
    sp.add_argument("--side", default="sell", choices=["sell", "buy"])
    sp.add_argument("--lot-main", type=float, default=0.01)
    sp.add_argument("--lot-over", type=float, default=0.01)
    sp.add_argument("--conf", type=float, default=0.70)
    sp.add_argument("--regime", type=int, default=0, choices=[0, 1, 2, 3, 4])
    sp.add_argument("--magic", type=int, default=0, help="0=auto dari HBState_*.state terbaru")
    sp.add_argument("--seq", type=int, default=0,
                    help="override SEQ — kirim 2x dgn nilai sama utk uji replay R7")
    sp.add_argument("--no-ping", action="store_true", help="tanpa PING dulu (uji REJECT REASON=SEQ)")
    sp = sub.add_parser("close", parents=[common], help="kirim CLOSE")
    sp.add_argument("--side", default="sell", choices=["sell", "buy"])
    sp.add_argument("--seq", type=int, default=0)
    sp = sub.add_parser("hb", parents=[common], help="tulis hb.txt berkala (--duration utk uji B2/B3)")
    sp.add_argument("--status", type=int, default=0, choices=[0, 1, 2, 3, 4])
    sp.add_argument("--model", type=int, default=1)
    sp.add_argument("--interval", type=float, default=1.0)
    sp.add_argument("--duration", type=float, default=0, help="0 = sampai Ctrl+C")
    sp = sub.add_parser("monitor", parents=[common], help="HB otomatis + prompt interaktif")
    sp.add_argument("--status", type=int, default=0, choices=[0, 1, 2, 3, 4])
    sp.add_argument("--model", type=int, default=1)
    sp.add_argument("--interval", type=float, default=1.0)
    sp.add_argument("--lot-main", type=float, default=0.01)
    sp.add_argument("--magic", type=int, default=0)
    sp = sub.add_parser("test", parents=[common], help="R3 otomatis: PING→OPEN→CLOSE")
    sp.add_argument("--side", default="sell", choices=["sell", "buy"])
    sp.add_argument("--lot", type=float, default=0.01)
    sp.add_argument("--magic", type=int, default=0)
    sp = sub.add_parser("r5", parents=[common], help="R5 otomatis: OPEN→HB stop→STALE→EMERGENCY CLOSE→pulih FRESH")
    sp.add_argument("--lot", type=float, default=0.01)
    sp.add_argument("--magic", type=int, default=0)
    sp.add_argument("--hold", type=int, default=8, help="detik HB tetap jalan setelah OPEN sebelum berhenti")
    sp = sub.add_parser("r67", parents=[common], help="R7 replay SEQ + R6 duplikat OPEN (1 sesi FRESH)")
    sp.add_argument("--lot", type=float, default=0.01)
    sp.add_argument("--magic", type=int, default=0)
    sub.add_parser("selftest", help="roundtrip packet + audit offset + hb.txt (tanpa EA)")

    args = ap.parse_args()
    if args.cmd is None:
        ap.print_help()
        print("\nContoh: python mock_brain.py selftest | ping | test | hb --duration 30 | monitor")
        return 2
    #--- isi default utk opsi umum yang tidak pernah muncul di argv
    for k, v in DEF.items():
        if not hasattr(args, k):
            setattr(args, k, v)

    handlers = {
        "ping": cmd_ping, "open": cmd_open, "close": cmd_close, "hb": cmd_hb,
        "monitor": cmd_monitor, "test": cmd_test, "r5": cmd_r5, "r67": cmd_r67,
        "selftest": cmd_selftest,
    }
    try:
        return handlers[args.cmd](args)
    except (TimeoutError, IOError, OSError, pywintypes.error) as e:
        print(f"❌ {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main())

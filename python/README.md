# HybridBasis Python — Bridge Tooling (Fase 3a)

Folder kerja Python untuk proyek HybridBasis (brain eksternal). Artefak pertama:
**`mock_brain.py`** (I-6) — mock brain uji untuk EA v1.38 EXTERNAL BRAIN.

> ⚠️ Tool UJI untuk akun **DEMO** — bukan trading live. Brain produksi (XGBoost,
> Redis, dsb.) menyusul di fase berikutnya.

## Lingkungan (terverifikasi 2026-11-19)

| Komponen | Status |
|---|---|
| Python | 3.14.3 (`C:\Users\p41j0\AppData\Local\Programs\Python\Python314`) |
| pip | 26.3 (di-upgrade dari 26.1.2) |
| pywin32 | terinstall (dipasang sesi ini) |
| pandas / numpy | 3.0.3 / 2.4.6 |
| pyarrow, scipy, scikit-learn, xgboost, MetaTrader5, redis | **belum** (dipasang saat Fase 2) |

## Setup EA sebelum uji

1. Chart demo (mis. USOIL M1) + IND + `HybridBasis_EA` v1.38.
2. Input EA: `InpUseExternalBrain=true`, `InpSyncKey=KeyEA` (default), `InpMySide=SIDE_MAIN`,
   `InpDataSource=DATA_LOCAL` (uji single broker dulu), lot kecil, `InpZScoreStopLoss=4.5` (opsional).
3. Log Experts harus menampilkan: `🧠 EXTERNAL BRAIN aktif | role=MAIN | pipe=\\.\pipe\MQL5_HB3_KeyEA_M_EXT ...`
4. Untuk uji slave/terminal-2: EA kedua `InpMySide=SIDE_OVERLAY`, tool dipanggil dengan `--role O`.

## Perintah `mock_brain.py`

```bash
cd D:\Development\HybridBasis_Python

python mock_brain.py selftest                  # tanpa EA: audit offset packet v4 + hb.txt
python mock_brain.py ping                      # handshake → ACK
python mock_brain.py test                      # R3 otomatis: PING→OPEN→CLOSE
python mock_brain.py open --side sell --lot-main 0.01
python mock_brain.py close --side sell
python mock_brain.py hb --duration 60          # HB 60 dtk lalu berhenti (uji B2/B3)
python mock_brain.py monitor                   # HB otomatis + prompt: ping/open/close/state/hb/quit
```

Opsi umum: `--files-dir <MQL5\Files terminal>` (default: data folder 776D2ACD ini),
`--key KeyEA`, `--role M|O`, `--timeout 3`, `--dry` (print packet hex tanpa kirim),
`--magic N` (0 = auto-detect dari `HBState_*.state` terbaru).

## Pemetaan regression test (spek §9)

| Test | Cara | Kriteria lulus |
|---|---|---|
| R2 | EA EXT on, JANGAN jalankan tool | Init OK log `🧠 EXTERNAL BRAIN aktif`; mode STALE dicek via `state_M.csv` kolom `mode`=2 (init memang mulai STALE, tanpa log transisi); pump tetap tulis state tiap 1s; tidak crash |
| R3 | `python mock_brain.py test` | 3× ACK `DONE`; EA log `🧠 [EXT] OPEN SELL OK` (✅ 2026-11-20, USOILF7) |
| R4 | `open` saat kondisi non-stationer (filter P2a on) | ACK `ERROR reason=MR(1)` — **tergantung kondisi pasar**; atau paksa lewat parameter IND (threshold ADF/Hurst) |
| R5 | `python mock_brain.py r5` | OPEN → HB berhenti (pipe tetap) → STALE @+5s → EMERGENCY @+30s + CLOSE ALL → HB lagi → pulih FRESH @+10s (✅ 2026-11-20) |
| R6 | `python mock_brain.py r67` | duplikat OPEN arah sama → `ERROR reason=STATE(6)`; butuh `InpAllowAveraging=false` (✅ 2026-11-20) |
| R7 | `python mock_brain.py r67` | OPEN seq=777 eksekusi → OPEN 777 lagi = REPLAY `DONE` tanpa eksekusi + log EA `SEQ replay seq=777` (✅ 2026-11-20) |
| R8 | 2 terminal (M+O), `monitor` di M, matikan monitor O | EA B log EMERGENCY & close kaki Overlay; EA A tetap FRESH |

`monitor` juga berguna untuk melihat state real-time: perintah `state` mencetak baris
terakhir `HB_Bridge/state_<M|O>.csv` (mode 0=FRESH/1=STALE/2=EMERGENCY).

## File bridge yang bersangkutan

```
<MQL5\Files>\HB_Bridge\hb.txt          ← tool tulis (atomic tmp+replace), EA baca
<MQL5\Files>\HB_Bridge\state_M.csv     ← EA tulis tiap 1s, tool baca (perintah state)
<MQL5\Files>\HB_Bridge\mock_brain_seq.json  ← counter SEQ persist tool
<MQL5\Files>\HBState_<magic>.state     ← EA (nama file dipakai tool utk auto-detect magic)
```

## Catatan teknis

- **Uptime domain**: tool & EA sama-sama pakai `GetTickCount64` (uptime mesin) → umur
  HB akurat walau tool/EA restart (PC yang sama).
- **SEQ**: monotonik persist di `mock_brain_seq.json`; EA menolak `seq <= lastSeq`
  (replay → ACK DONE tanpa eksekusi = uji R7). **Perhatian**: OPEN dengan seq besar
  (mis. 777) menaikkan `lastSeq` → semua perintah berikut dgn seq lebih kecil jadi
  replay no-op sampai seq menyusul (makanya `r67` menempatkan R7 paling akhir dan
  CLOSE-nya pakai seq 778).
- **PING wajib** sebelum OPEN pertama / setelah brain restart (`SESSION` berubah) —
  uji negatif: `open --no-ping` → ACK `ERROR reason=SEQ(5)`.
- **FRESH butuh pipe terhubung**: kandidat B1 = HB fresh DAN pipe connected. Proses
  `hb` mandiri tidak connect pipe → pemulihan EMERGENCY tertahan → OPEN gagal
  HBSTALE (terbukti 2026-11-20). Semua test yang butuh FRESH (`test`, `r5`, `r67`)
  menjalankan HB + pipe dalam satu proses.
- **Cooldown P5 = 3 BAR** (bukan detik; M1 ≈ 3 menit): di-set oleh CLOSE (bahkan
  CLOSE no-op saat FLAT) dan EMERGENCY CLOSE ALL. OPEN saat cooldown → ACK
  `ERROR reason=STATE` **tanpa log EA** (guard senyap). `r67` menunggu
  cooldown==0 sebelum tiap fase OPEN.
- **EA tidak hot-reload dari compile CLI**: recompile MetaEditor CLI hanya menulis
  EX5 baru; EA yang jalan tetap binary lama sampai di re-attach manual. Cek versi
  jalan lewat `exec_ver` di ACK (138 = v1.38.0, 139 = v1.38.1 patch EXEC).
- **Packet v4** 160 byte; layout di-audit oleh `selftest` (18 assertion).
- **REASON EXEC=10** (v1.38.1, exec_ver=139): kegagalan eksekusi broker
  (market closed, dsb.) kini terpisah dari STATE=6.

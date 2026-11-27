# HybridBasis

Stat-arb / basis trading system MQL5 + brain Python eksternal.

> **REPO PRIVAT** — kode proprietary + expired-date protection. Jangan publikasikan.

## Komponen

| Path | Isi | Versi |
|---|---|---|
| `MQL5/Experts/HybridBasis_EA.mq5` | EA utama: 5 pilar risiko (P1 z-stop, P2a MR filter ADF+Hurst, P2b OLS hedge, P3 shadow, P4 aggregate, P5 liquidity/cooldown) + FSM + pipe v3 + **EXTERNAL BRAIN** | v1.38.1 |
| `MQL5/Indicators/HybridBasis_Ind.mq5` | IND: hitung basis, SMA MA, band adaptif (σ delta, population), z-score, quantile, sinyal FSM (replica), shadow panel | v2.12 |
| `MQL5/Experts/DataFeeder_EA.mq5` | Tick CSV logger untuk bridge Python (per-terminal `MQL5\Files\HB_Bridge\tick.csv`) | v1.00 |
| `python/mock_brain.py` | Mock brain uji: CLI ping/open/close/hb/monitor/test/r5/r67/selftest, packet v4 build/parse, heartbeat, SEQ persist | v1.0 |
| `python/README.md` | Cara pakai tool + pemetaan regression test R2–R8 | — |
| `docs/Kode_Penjelasan_dan_Panduan_HybridBasis.md` | Dokumen panduan lengkap (arsitektur, parameter, mode-mode, §10-bis EXTERNAL BRAIN, changelog) | — |
| `docs/SPEK_Fase3a_v1.38_ExternalBrain_dan_DataFeeder.md` | Spesifikasi Fase 3a (pipe EXT v4 160B, behavior matrix B1–B3, fail-safe, test R1–R10) | — |
| `presets/HybridBasis_R2_EXTbrain.set` | Preset input EA untuk uji EXT (EXT on, shadow off, SIDE_MAIN) | — |

## Arsitektur singkat

```
IND (basis/MA/band/z-score) → buffer → EA (FSM + fail-safe)
                                       │ pipe HB3 v3 (104B) ── EA ↔ EA (2 terminal, DATA_PIPE)
                                       │ pipe EXT v4 (160B) ── Python brain (B1 FRESH authority)
                                       │ file hb.txt        ── heartbeat 5s/30s → B2 STALE → B3 EMERGENCY
                                       │ file state_*.csv   ── status balik ke brain (1s)
DataFeeder → tick.csv → Python (Fase 2: features → XGBoost regime → OPEN/CLOSE)
```

## Status

- Fase 1 (jembatan): **selesai & live-verified** — R2, R3, R5, R6, R7 lulus di demo USOIL/USOILF7 (2026-11-20)
- Sisa uji: R1 (tester default-off), R4 (gate MR), R8 (2 terminal)
- Fase 2 (brain Python: tick_collector → features → train_regime XGBoost): **belum mulai**

## Lingkungan dev

- MetaTrader 5 (FBS), MQL5, MetaEditor CLI compile
- Python 3.14 + pywin32 (tool uji); Fase 2 nanti: pandas/numpy/xgboost
- Uptime heartbeat domain `GetTickCount64`; transport named pipe Win32

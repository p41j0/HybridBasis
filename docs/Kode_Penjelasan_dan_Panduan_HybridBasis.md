# Kode Penjelasan & Panduan HybridBasis (IND v2.12 + EA v1.38)

**Versi dokumen**: 2026-11-19
**Versi kode**: HybridBasis_Ind **v2.12** (2596 baris) + HybridBasis_EA **v1.37** (3604 baris)
**Author**: Agus Paijo
**Exp-date proteksi**: `2026.12.31 23:59` (di-cek di OnInit keduanya)

Dokumen ini menjadi **pondasi pengembangan selanjutnya**. Berisi: (1) arsitektur & relasi EA↔IND, (2) penjelasan isi kode keduanya, (3) panduan pemasangan & pengisisan parameter untuk Live dan Strategy Tester, (4) mode operasi (LOCAL/PIPE, Shadow, Aggregate), (5) troubleshooting.

---

## Daftar Isi

1. [Arsitektur & Relasi EA ↔ IND](#1-arsitektur--relasi-ea--ind)
2. [Penjelasan Kode IND (v2.12)](#2-penjelasan-kode-ind-v212)
3. [Penjelasan Kode EA (v1.38)](#3-penjelasan-kode-ea-v138)
4. [Pemasangan Live (mode normal)](#4-pemasangan-live-mode-normal)
5. [Panduan Parameter IND (49 input, 12 group)](#5-panduan-parameter-ind-49-input-12-group)
6. [Panduan Parameter EA (63 input, 14 group)](#6-panduan-parameter-ea-63-input-14-group)
7. [Workflow Backtest & Optimization (Strategy Tester)](#7-workflow-backtest--optimization-strategy-tester)
8. [Mode Shadow Execution (P3)](#8-mode-shadow-execution-p3)
9. [Mode Aggregate Risk (P4)](#9-mode-aggregate-risk-p4)
10. [Mode DATA_PIPE (2 broker)](#10-mode-data_pipe-2-broker)
10-bis. [Mode EXTERNAL BRAIN (brain Python eksternal)](#10-bis-mode-external-brain-brain-python-eksternal)
11. [Troubleshooting](#11-troubleshooting)
12. [Version History Singkat](#12-version-history-singkat)

---

## 1. Arsitektur & Relasi EA ↔ IND

HybridBasis adalah sistem **basis trading** (statistical arbitrage / mean reversion) untuk pasangan simbol yang cointegrated (mis. USOIL vs USOILZ6 futures, atau 2 broker untuk simbol sama). Arsitektur memisahkan **tampilan/perhitungan** (IND) dari **eksekusi** (EA):

```
┌─────────────────────────────────────────────────────────────────┐
│  CHART (1 broker, 1 instance)                                    │
│                                                                  │
│  ┌──────────────────────────┐    ┌──────────────────────────┐   │
│  │  HybridBasis_Ind v2.12   │    │  HybridBasis_EA v1.37   │   │
│  │  (sub-window)             │    │  (main chart)            │   │
│  │                           │    │                           │   │
│  │  • Hitung basis/MA/band  │◄───┤  • Read buffer IND       │   │
│  │  • Plot 4 buffer          │    │    (basis/MA/up/lo)      │   │
│  │  • Panel tampilan         │    │  • FSM sinyal            │   │
│  │  • Shadow Panel (baca GV) │◄───┼──┐                       │   │
│  │  • Sinyal mean-reversion │    │  │ • Eksekusi broker     │   │
│  │                           │    │  │ • 5 pilar risiko      │   │
│  └──────────────────────────┘    │  │ • Publish GV shadow   │   │
│                                   │  │   (HB_Shadow_*)        │   │
│                                   │  └──┐                    │   │
│                                   │     │ marker GV          │   │
│                                   │     │ HB_Shadow_EA_      │   │
│                                   │     │   ChartID_<id>     │   │
│                                   │     │ = <magic>          │   │
│                                   └─────┘                    │   │
│                                                               │   │
└───────────────────────────────────────────────────────────────┘
                              │
                              │ (mode DATA_PIPE)
                              ▼
┌───────────────────────────────────────────────────────────────┐
│  CHART broker-2 (slave)                                       │
│  HybridBasis_EA v1.37 (SIDE_OVERLAY)                           │
│  • Eksekusi kaki Overlay via Win32 named-pipe                  │
└───────────────────────────────────────────────────────────────┘
```

### Prinsip arsitektur

1. **Single Source of Truth untuk parameter analitik**: parameter band/MA/quantile/adaptive hanya ada di IND. EA tak punya input analitik (kecuali group "KHUSUS BACKTEST" yang dipakai hanya di tester atau saat fallback). Di Live dengan IND visual, EA membaca konfigurasi dari buffer IND — ubah input IND langsung berdampak.

2. **EA = mesin eksekusi**: EA membaca 4 buffer IND (basis, MA, upper, lower) via `CopyBuffer`, evaluasi sinyal via FSM mean-reversion, eksekusi broker. EA sendiri tidak menghitung basis.

3. **Reuse vs fallback**: di Live, EA prioritas reuse IND visual user pasang (`FindChartIndicatorHandle`). Bila tak ada (mis. user lupa pasang IND, atau sedang di Strategy Tester), EA spawn IND sendiri via `iCustom` (fallback). Fallback pakai suffix SyncKey `_EA` supaya pipe name-nya beda dari visual IND (anti collision).

4. **Auto-discovery shadow magic**: EA publish marker GV `HB_Shadow_EA_ChartID_<chartId> = <magic>`. IND baca marker via `ChartID()` sendiri → exact match → tampilkan data shadow EA di chart itu. Nol input manual, nol ambiguitas multi-EA di chart berbeda.

5. **5 pilar risiko** di EA: P1 z-score stop-loss, P2a MR-separator filter (ADF+Hurst), P2b OLS hedge ratio, P3 shadow execution (paper trade), P4 aggregate risk (multi-pair), P5 loss-aware cooldown + liquidity filter.

### Konstanta identitas

| Konstanta | Nilai | Kegunaan |
|---|---|---|
| `INDI_NAME` | `"HybridBasis_Ind"` | Nama file IND (dipakai `iCustom`) |
| Shortname IND | `"HybridBasis(LOCAL)"` atau `"HybridBasis(PIPE)"` | Set via `IndicatorSetString` — dipakai EA cari visual IND (`StringFind "HybridBasis("`) |
| Pipe prefix IND | `\\.\pipe\MQL5_HybridBasis_<key>_<M\|O>` | Transport tick data IND↔IND (mode PIPE) |
| Pipe prefix EA | `\\.\pipe\MQL5_HB3_<key>[_EA]_<M\|O>` | Transport cmd/ack EA↔EA (mode PIPE) |
| GV shadow | `HB_Shadow_<magic>_<field>` | 10 GV: Mirror, PnL, TradeId, Wins, Losses, GrossProfit, GrossLoss, LastEntry, LastExit, InPos |
| GV marker | `HB_Shadow_EA_ChartID_<chartId> = <magic>` | Auto-discovery IND |
| State file EA | `HBState_<magic>.state` | Persistensi FSM (magic, g_inXPos, cooldown, dll) |
| Shadow file | `HB_Shadow_<magic>.csv` + `.state` | Log paper trade + persistensi virtual P/L |
| Aggregate file | `HB_Agg_<magic>.agg` | Heartbeat multi-pair (FILE_COMMON) |
| Magic generation | `HashStringDJB2("HybridBasis_EA\|chart=<ChartID>") & ((1<<52)-1)` | 52-bit, presisi penuh di double GV |

---

## 2. Penjelasan Kode IND (v2.12)

File: `HybridBasis_Ind.mq5` (2596 baris). Tipe: custom indicator, **sub-window** (`indicator_separate_window`).

### 2.1 Property & buffer

```mql5
#property version "2.12"
#property indicator_separate_window
#property indicator_buffers 5
#property indicator_plots 4
```

5 buffer (1 color buffer + 4 data), 4 plot:
- Plot 1 `BasisBuffer` — `DRAW_COLOR_LINE` (LimeGreen=contango, Crimson=backwardation), width 2
- Plot 2 `MABuffer` — `DRAW_LINE` (Yellow), width 1
- Plot 3 `UpperBandBuffer` — `DRAW_LINE` (DodgerBlue, STYLE_DOT) — Resistance
- Plot 4 `LowerBandBuffer` — `DRAW_LINE` (Magenta, STYLE_DOT) — Support
- `ColorBuffer` (INDICATOR_COLOR_INDEX) — indeks warna untuk Plot 1

Level horizontal "Parity" di y=0 (STYLE_DOT, clrGray) untuk visualisasi basis=0.

### 2.2 Enum

8 enum input (dipakai di parameter user):

| Enum | Anggota | Nilai | Kegunaan |
|---|---|---|---|
| `ENUM_DATA_SOURCE` | `DATA_LOCAL` / `DATA_PIPE` | 0 / 1 | Sumber data: 1 broker atau 2 broker via pipe |
| `ENUM_BASIS_SIDE` | `SIDE_MAIN` / `SIDE_OVERLAY` | 0 / 1 | Peran di pipe (MAIN=master, OVERLAY=slave) |
| `ENUM_PRICE_MODE` | `PRICE_MID` / `PRICE_MAIN_BID_OVERLAY_ASK` / `PRICE_MAIN_ASK_OVERLAY_BID` | 0 / 3 / 4 | Gate arah eksekusi: main+overlay pakai mid/bid/ask |
| `ENUM_PANEL_TARGET` | `PANEL_MAIN` / `PANEL_WINDOW` / `PANEL_BOTH` | 0 / 1 / 2 | Target render panel |
| `ENUM_RENDER_MODE` | `RENDER_PLOT` / `RENDER_OBJECT` / `RENDER_BOTH` | 0 / 1 / 2 | Cara render basis: bar-based plot / objek trend sub-second / hybrid |
| `ENUM_BAND_METHOD` | `BAND_ASYMMETRIC` / `BAND_ADAPTIVE` / `BAND_QUANTILE` | 0 / 1 / 2 | Metode band |
| `ENUM_ADAPTIVE_DIR` | `ADAPTIVE_WIDEN` / `ADAPTIVE_TIGHTEN` | 0 / 1 | Arah adaptive (K naik/turun saat vol naik) |
| `ENUM_HIST_STATUS` | `HIST_LIVEONLY`/`LOADING`/`PARTIAL`/`READY` | -1/0/1/2 | Status fill history (internal) |

Catatan: nama `ENUM_MY_SIDE` di task → sebenarnya `ENUM_BASIS_SIDE`. `ENUM_PANEL_TAB` tak ada → yang ada `ENUM_PANEL_TARGET`.

### 2.3 Input groups (49 input, 12 group)

Total 49 input, urutan group sesuai deklarasi (lihat Section 5 untuk panduan nilai).

| # | Group | Jumlah input | Ringkas |
|---|---|---|---|
| 1 | SUMBER DATA | 3 | DataSource, MainSymbol, OverlaySymbol |
| 2 | KONEKSI 2 BROKER (PIPE mode) | 6 | SyncKey, MySide, MaxDataDelay, MaxTickAgeSec, ClockSkewTolSec, MaxTickDeltaMs |
| 3 | PANEL & METRIK | 10 | ShowPanel, PanelTarget, FontSize, PanelX, PanelY, 5 color |
| 4 | RENDER GRAFIK BASIS | 4 | RenderMode, LineWidth, ChartSampleSec, MaxSamples |
| 5 | PERHITUNGAN BASIS | 4 | PriceMode, UsePercentage, MAPeriod, MinValidSamples |
| 6 | METODE BAND | 1 | BandMethod |
| 7 | ASYMMETRIC BAND | 1 | BandMultiplier (K) |
| 8 | ADAPTIVE BAND | 6 | AdaptiveBeta, KMin, KMax, VolFast, VolSlow, AdaptiveDir |
| 9 | QUANTILE BAND | 3 | QuantileWindow, UpperQuantile, LowerQuantile |
| 10 | HISTORY LOCAL | 2 | FillLocalHistory, HistoryBars |
| 11 | SINYAL MEAN REVERSION | 7 | EnableSignals, PipeWarmupBars, ConfirmationBars, ArmedExpiryBars, CooldownBars, LogSignals, ShowSignalPanel |
| 12 | SHADOW PANEL (v2.10) | 2 | ShowShadowPanel, ShadowMagic |

### 2.4 Fungsi kunci

**Lifecycle**: `OnInit` (validasi 30+ input, build prefix objek unik `HBInd_<ChartID>_<TickCount>_`, resolve symbol, SetIndexBuffer 5 buffer, set plot style, EventSetMillisecondTimer 100ms), `OnCalculate` (init buffer, FillLocalHistory di LOCAL, ProcessBasis), `OnTimer` (ProcessBasis saat tick jarang), `OnDeinit` (cleanup pipe, ObjectsDeleteAll).

**Pipe transport** (PIPE mode): `CreateServerPipeCore` (named pipe Win32), `HousekeepingServer`/`HousekeepingClient` (re-create + retry), `WriteAll`/`WriteMyData` (publish packet BasisData), `ReadRemote`/`DrainClientPipe`/`ProcessRxBuffer` (parse packet peer), `ValidatePeerIdentity` (cek side+symbol), `TrackPeerSequence` (deteksi gap).

**Price & basis**: `MainPriceFrom`/`OverlayPriceFrom` (ekstrak harga sesuai PriceMode), `GetPrices` (ambil bid/ask lokal atau dari peer pipe), `GetBasis` (basis = overlay−main, atau `basis/main × 100` bila UsePercentage).

**MA & band**: `ComputeRingMA` (MA + band dari ring buffer, mode object), `ComputeBarMA` (MA + band per-bar, mode plot), `QuantileOf` (kuantil + interpolasi linear). 3 metode band:
- `BAND_ASYMMETRIC`: K × stdUp / K × stdDown (asimetris)
- `BAND_ADAPTIVE`: K = base × R^β, R = σ_fast/σ_slow, clamp [KMin, KMax]
- `BAND_QUANTILE`: kuantil residual (Q95/Q05)

**Sampling object-mode**: `PushSample` (tulis ring + OBJ_TREND segmen), `UpdateScale` (Y-range auto), `UpdateCurVal` (label nilai terakhir).

**Panel**: `DrawPanelOn` (panel utama 10 baris: Main/Overlay/Basis/Contango-Backwardation/LastSignal/Pos/Warmup/BandMethod/HistStatus), `UpdateShadowPanel` (shadow monitor 10 baris, lihat Section 2.5).

**Sinyal**: `DetectSignalsClosedBar` (state machine mean-reversion pada closed bar: armed → entry → in-pos → exit via cross-MA; cooldown; armed-expiry), `LogSignal` (Print bila InpLogSignals), `IsNewBar`.

**Helpers**: `SetLabel`/`TrendSeg` (OBJ_LABEL/OBJ_TREND), byte marshalling `PutUShort`/`GetUInt`/`SetFixedStr` (packet pipe), `Win32ErrorText`, `FillLocalHistory` (CopyRates pre-fill), `CheckExpiration` (exp-date), `ValidateKey` (SyncKey format).

### 2.5 Mekanisme Shadow Panel (auto-discover)

`UpdateShadowPanel` (L1762) — 2-tier magic resolution:

1. **Manual**: `effMagic = InpShadowMagic` (default 0).
2. **Auto-discover** (bila `InpShadowMagic==0`): baca marker GV `HB_Shadow_EA_ChartID_<ChartID()>`. Bila ada → `effMagic = (long)GlobalVariableGet(marker)`. Header tampilkan suffix ` (auto)`.

Setelah magic diketahui, baca 10 GV `HB_Shadow_<magic>_<field>`:

| Field | Tipe | Tampilan |
|---|---|---|
| Mirror | bool | "Mirror: ON (paper+real)" / "OFF (paper-only)" |
| PnL | double | "vP/L: +X.XX" (warna hijau/merah) |
| TradeId | ulong | "Trades: N" |
| Wins / Losses | int | "W/L: X / Y" |
| GrossProfit / GrossLoss | double | "Gross: P=X L=Y" |
| LastEntry / LastExit | datetime | "Entry: <time>" / "Exit: <time>" |
| InPos | bool | "InPos: OPEN" / "FLAT" |

Win Rate (WR) = wins/(w+l)×100. Profit Factor (PF) = grossP/grossL.

Diagnostik: bila GV `_Mirror` tak ada → log throttled 60 detik "GV belum tersedia"; transisi absent→present → log sekali "✅ Shadow Panel terhubung ke EA".

### 2.6 Dependensi

- **Nol `.mqh` include** — semua native
- Win32: `kernel32.dll` (named pipe), `ntdll.dll` (RtlGetLastWin32Error)
- MQL5 API: SymbolInfoTick, CopyRates, GlobalVariable, ObjectCreate, ChartWindowFind, SetIndexBuffer, EventSetTimer, dll
- Proteksi: exp-date `2026.12.31 23:59`

### 2.7 Konstanta pipe IND

```
FH_PIPE_PREFIX    = "\\.\\pipe\\MQL5_HybridBasis_"
FH_PIPE_MAGIC    = 0x48424153   ("HBAS")
FH_PIPE_VERSION  = 3
FH_MSG_DATA      = 10
FH_HEADER_SIZE   = 28 byte (magic+ver+msg+size+seq+tick_msc)
BasisData struct = 116 byte (seq, bid, ask, local_tick, market_tick_msc, login, side, digits, symbol[24], broker[32], currency[8])
```

---

## 3. Penjelasan Kode EA (v1.37)

File: `HybridBasis_EA.mq5` (3604 baris). Tipe: Expert Advisor.

### 3.1 Property & enum

```mql5
#property version "1.37"
#property description "HybridBasis_Ind + LOCAL / PIPE (2 broker Allow DLL imports)."
```

Tidak ada `#property tester_indicator` eksplisit — tester auto-add via iCustom (log compile konfirmasi).

10 enum: 7 mirror IND (ENUM_DATA_SOURCE, ENUM_BASIS_SIDE, ENUM_PRICE_MODE, ENUM_PANEL_TARGET, ENUM_RENDER_MODE, ENUM_BAND_METHOD, ENUM_ADAPTIVE_DIR — `ENUM_HIST_STATUS` hanya ada di IND, tidak dideklarasikan di EA) + 3 EA-only:
- `ENUM_HEDGE_MODE`: `HEDGE_FIXED=0`, `HEDGE_CONTRACT_VALUE=1`, `HEDGE_DYNAMIC=2`, `HEDGE_OLS_PRICE=3`
- `ENUM_PIPE_PHASE`: `PP_IDLE`, `PP_OPEN_SENT`, `PP_OPEN_CANCEL_SENT`, `PP_CLOSE_SENT` (async FSM v1.25)
- `ENUM_PIPE_RESULT`: `PR_NONE`, `PR_OPEN_OK`, `PR_OPEN_FAIL`, `PR_CLOSE_OK`, `PR_CLOSE_FAIL`

### 3.2 Input groups (63 input, 14 group)

Total 63 input (62 dalam 14 group formal + 1 di luar group header: `InpBridgePollMs`):

| # | Group | Jumlah | Ringkas |
|---|---|---|---|
| 1 | SUMBER DATA | 3 | DataSource, MainSymbol, OverlaySymbol |
| 2 | KONEKSI 2 BROKER (PIPE mode) | 2 | SyncKey, MySide |
| 3 | IDENTITAS MAGIC | 1 | MagicOverride (0=auto) |
| 4 | GATE ARAH EKSEKUSI | 1 | PriceMode (harus sama dgn IND) |
| 5 | **PARAMETER INDIKATOR (KHUSUS BACKTEST)** | 14 | UsePercentage, MAPeriod, MinValidSamples, BandMethod, BandMultiplier, AdaptiveBeta/KMin/KMax/VolFast/VolSlow/AdaptiveDir, QuantileWindow/Upper/Lower |
| 6 | SINYAL MEAN REVERSION | 5 | EnableSignals, PipeWarmupBars, ConfirmationBars, ArmedExpiryBars, CooldownBars |
| 7 | Z-SCORE STOP-LOSS (P1) | 3 | ZScoreStopLoss, ZScoreLookback, ZScoreMinBars |
| 8 | FILTER MEAN-REVERSION (P2a) | 6 | UseMRFilter, ADFThreshold, HurstThreshold, HurstBiasCorrection (v1.36), MRFilterLookback, MRFilterMinBars |
| 9 | EKSEKUSI | 6 | HedgeMode, FixedRatio, LotSize, Slippage, LegTimeoutMs, AllowAveraging |
| 10 | OLS HEDGE (P2b) | 4 | OLSLookback, OLSMin, OLSMax, OLSMinBars |
| 11 | SHADOW EXECUTION (P3) | 7 | ShadowMode, ShadowLogFile, ShadowResetCSV, ShadowMirror, ShadowStateFile, ShadowPersistState, ShadowRefreshTick |
| 12 | MULTI-PAIR AGGREGATE RISK (P4) | 6 | MaxAggLotsMain, MaxAggNotionalUSD, DDBrakePct, DDBrakeBars, AggRefreshSec, AggUseCommonFolder |
| 13 | FILTER SINYAL (P5) | 3 | LossCooldownMult, MaxSpreadPts, MinTickVolume |
| 14 | Take Profit | 1 | TPpoints |

### 3.3 Global state penting

| Variabel | Tujuan |
|---|---|
| `g_magic` | Magic 52-bit (auto hash ChartID atau InpMagicOverride) |
| `g_stateFile` | `HBState_<magic>.state` — persist FSM |
| `g_shadowFile` / `g_shadowStateFile` | Log paper trade + persistensi virtual |
| `g_aggSelfFile` | `HB_Agg_<magic>.agg` — heartbeat multi-pair |
| `g_indiHandle` / `g_indiOwned` | Handle IND + flag kepemilikan (reuse user vs iCustom fallback) |
| `g_isMaster` / `g_bridgeKey` | Role MAIN/OVERLAY + key pipe |
| `g_inSellPos` / `g_inBuyPos` / `g_armedSell` / `g_armedBuy` | FSM sinyal |
| `g_shadow*` (PnL, Wins, Losses, GrossProfit/Loss, EntryTime, ExitTime, EntryPrice, Side, Lot, Mirror) | Shadow state (P3) |
| `g_agg*` (LotsMainSelf/All, NotionalSelf/All, InstanceCount, EquityPeak, DDBrakeLeft) | Aggregate risk (P4) |
| `g_olsBeta` / `g_olsValid` | OLS hedge ratio (P2b) |
| `g_hedgeRatio` | Ratio siap pakai (lotO = lotM × g_hedgeRatio) |
| `g_basisT/Prev`, `g_maT/Prev`, `g_upT/Prev`, `g_loT/Prev` | Buffer IND bar tertutup T & T-1 |
| `g_pipe` (struct PendingPipe), `g_pipeResult` | Async pipe FSM |
| `g_slave*` (InPos, IsSell, TickValue, TickSize, ContractSize, Session) | Slave protocol state |

### 3.4 Fungsi kunci (signature + tujuan)

**Lifecycle**: `OnInit` (L1640, lihat Section 3.5), `OnTick` (L2192, lihat Section 3.6), `OnDeinit` (L2104: SaveState + SaveShadowState + cleanup 10 GV shadow + marker GV + agg heartbeat + release iCustom + close pipe + kill timer), `OnTimer` (slave: PipePollSlave; master: noop), `OnTradeTransaction` (log retcode non-sukses).

**IND discovery**: `FindChartIndicatorHandle("HybridBasis(")` (iterasi ChartIndicatorsTotal, return ChartIndicatorGet handle via shortname string), `TryReuseChartIndicator` (tiap 60s coba switch fallback→visual), `PrintIndConfigChecklist` (cetak konfigurasi yang EA harapkan).

**iCustom fallback** (61 argumen = 12 group header + 49 input): `iCustom(_Symbol, g_chartTF, "HybridBasis_Ind", ...12 group header + 49 input...)`. SyncKey pakai suffix `_EA` (v1.31 fix pipe collision). Group 5-9 pakai input backtest EA (v1.35).

**Hedge ratio**: `UpdateDynamicHedgeRatio` (HEDGE_DYNAMIC: vpu live tiap bar), `UpdateContractValueHedgeRatio` (HEDGE_CONTRACT_VALUE: vpu ratio, master pakai slave specs), `CalcOLS_Beta` (regresi OLS harga level), `UpdateOLSHedgeRatio` (HEDGE_OLS_PRICE: (csM/csO)/β bila valid, else fallback CONTRACT_VALUE).

**Aggregate risk (P4)**: `CalcSelfExposure` (total lots+notional posisi magic lokal), `AggWriteSelfHeartbeat` (tulis HB_Agg_<magic>.agg), `AggReadHeartbeat` (baca peer, stale check 3× refresh), `AggRefresh` (scan FileFindFirst HB_Agg_*.agg), `AggUpdateDDBrake` (pantau equity, set DDBrakeLeft bila DD > pct), `AggEntryAllowed` (gate: DD brake + limit lots/notional).

**Filter (P5)**: `EffectiveCooldown` (cooldown × LossCooldownMult bila trade terakhir rugi), `LiquidityFilterOK` (spread + tick volume gate), `CaptureClosedPnL` (set g_lastTradeWasLoss sebelum close), `CalcShadowOpenPL` (unrealized virtual P/L).

**Pipe**: `CreateServerPipeCore`/`HousekeepingServer`/`HousekeepingClient`/`WriteAll`/`DrainClientPipe` (Win32 pipe lifecycle), `BuildPacket` (104-byte wire packet), `ProcessMasterRxPacket`/`ProcessSlaveRxPacket` (parse ACK/SPEC/STATE/CMD), `SlaveExecuteOpen`/`SlaveExecuteClose` (slave eksekusi Overlay broker-2), `PipeSendCommand` (async: set g_pipe.phase + return langsung), `PipePoll` (master: cek ack/timeout non-blocking), `HandlePipeResult` (transisi g_inXPos + cooldown), `MasterRepairCheck` (deteksi orphan Main vs slaveState, kirim CLOSE repair async).

**Sinyal/FSM**: `ReadClosedBar` (CopyBuffer 4 buffer shift=1), `CalcResidualStdDev` (stdDev residual basis-MA), `CalcZScore` (P1 z-score), `CalcHurst` (R/S Hurst exponent, P2a), `CalcDFStat` (Dickey-Fuller lag=0, P2a), `MRSeparatorFilterOK` (gate H<threshold AND t<kritis), `ProcessSignalFSM` (L2473: replica IND FSM + gate aggregate+liquidity+PriceMode+entry/exit/z-stop).

**Shadow (P3)**: `ShadowWriteHeader` (CSV header 22 kolom), `ShadowLogTrade` (1 baris append), `ShadowOpenBasisPosition`/`ShadowCloseBasisPosition` (paper OPEN/CLOSE + P/L), `RefreshShadowMirror` (read GV override atomic), `PublishShadowGV` (publish 9 GV + marker ChartID), `SaveShadowState`/`LoadShadowState` (persistensi virtual, fail-safe).

**Eksekusi live**: `OpenBasisPosition` (shadow path + real broker kaki Main + LOCAL sync kaki Overlay / PIPE async PipeSendCommand), `CloseBasisPosition` (CaptureClosedPnL + CloseMagic Main + LOCAL sync / PIPE async), `HasMagicPosition`/`CloseMagicPositions` (3-pass PositionClose), `ReconcilePositions` (sinkron FSM ↔ posisi broker saat OnInit, orphan → close).

**State persistence**: `SaveState`/`LoadState` (HBState_<magic>.state, 11 key + magic+version validation), `HashStringDJB2` (DJB2 64-bit + Murmur avalanche untuk magic generation).

### 3.5 Alur OnInit (high-level)

1. `CheckExpiration()` → tolak bila lewat exp-date.
2. Validasi input EA-only (InpLotSize>0, InpLegTimeoutMs≥100, InpAggRefreshSec≥1, HEDGE_FIXED→InpFixedRatio>0).
3. Isolasi `DATA_PIPE + MQL_TESTER` → INIT_FAILED (pipe tak didukung tester).
4. Identitas bridge: `g_isMaster`, `g_bridgeKey` (default "HybridBasis"), master session id.
5. Resolve simbol role-aware (Main/Overlay swap tergantung DataSource+side), main≠overlay.
6. Sanity-check role vs chart symbol (warning bila MASTER attach di chart overlay).
7. SymbolSelect + digits + specs (tick value/size/contract size kedua simbol).
8. Hedge ratio init sesuai InpHedgeMode.
9. **Magic generation 52-bit** (v1.34): `HashStringDJB2("HybridBasis_EA|chart=<ChartID>") & ((1<<52)-1)`. Warning bila override ≥ 2^52 saat shadow.
10. Shadow file init (P3), aggregate heartbeat init (P4).
11. CTrade config (magic, deviation, filling mode).
12. Clamp cooldown & filter input.
13. **Bypass FindChartIndicatorHandle di tester** (v1.35): `inTester` → langsung INVALID_HANDLE; non-tester → cari visual IND.
14. Reuse visual IND bila ketemu (`g_indiOwned=false`), atau fallback iCustom (61 arg, SyncKey+_EA, pakai input backtest di G5-9, panel=false, magic di arg terakhir).
15. ReconcilePositions + LoadState + LoadShadowState (bila persist).
16. Init port-FSM (effConfirmationBars, barsElapsed warmup+1).
17. Pipe bridge init bila DATA_PIPE (server+client, slave EventSetMillisecondTimer).
18. Update hedge ratio sekali di init.
19. Print init success.

### 3.6 Alur OnTick (high-level)

1. `RefreshShadowMirror()` + `PublishShadowGV()` (P3, tiap InpShadowRefreshTick).
2. Enable check: bila `!InpEnableSignals` return.
3. `TryReuseChartIndicator()` (v1.31, tiap 60s).
4. IndiHandle gate: bila INVALID_HANDLE return. PIPE slave return (slave pakai OnTimer).
5. Pipe I/O master (skip saat shadow): Housekeeping + PipePoll + HandlePipeResult + MasterRepairCheck.
6. Bar gate: closedBar `iTime(main, TF, 1)`; bila sama dgn g_lastProcessedBar return; bila pipe pending return.
7. `ReadClosedBar` (CopyBuffer 4 buffer).
8. Sanity check IND buffer (lo ≤ ma ≤ up, throttle 60s).
9. Slave SPEC readiness check (PIPE master + butuh slave specs).
10. Update hedge ratio (Dynamic/ContractValue/OLS).
11. `g_barsElapsed++`; bila < PipeWarmupBars return.
12. `AggRefresh()` + `AggUpdateDDBrake()`.
13. `ProcessSignalFSM` (SELL/BUY: cross-MA exit, z-stop exit, averaging, armed/confirmation/cooldown/expiry, entry gate agg+liquidity+PriceMode, Open/Close).
14. Decrement cooldown bila bar baru.

### 3.7 5 pilar risiko (P1-P5)

**P1 — Z-Score Stop-Loss** (`InpZScoreStopLoss`): proteksi structural break. Residual stdDev dari (basis-MA) sepanjang `InpZScoreLookback`. Z = (basisT - maT)/stdDev. Exit paksa bila z > threshold (SELL) atau z < -threshold (BUY). Set armedExpired (anti re-entry sampai basis pulih). Aktif setelah `InpZScoreMinBars`.

**P2a — MR Separator Filter** (`InpUseMRFilter`): blok entry bila non-mean-reverting. Hitung Hurst exponent (R/S) + Dickey-Fuller lag=0 dari residual. Gate: H < `InpHurstThreshold` AND t < `InpADFThreshold` (default -2.86, kritis 5% MacKinnon). Aktif setelah `InpMRFilterMinBars`.

**v1.36 Hurst bias correction** (`InpHurstBiasCorrection`): Anis-Lloyd correction untuk single-block R/S pada sampel kecil (N<200) yang cenderung overestimate H untuk random walk (N=120 acak sering H≈0.55 padahal teoritis 0.5). Formula (**di-fix di v1.37**, domain log): `bias = log(E[R/S]_RW)/log(n) - 0.5`, `H_corrected = H_raw - bias`, dimana `E[R/S]_RW = ((n-0.5)/n)·√(2/(nπ))·Σ√((n-i)/i)` — untuk n=120: E[R/S]≈12.5 (skala √n) → bias≈0.028. Safety clamp [0,1]. Default `false` (backward compatible — perilaku v1.35 identik). Saat `false` dan H di 0.50-0.65, log tampilkan `⚠️ Area bias (N kecil) — pertimbangkan InpHurstBiasCorrection=true` (deteksi false-positive).

⚠️ **Build v1.36 lama (< 2026-11-19)**: formula `H_raw - (E[R/S]-0.5)` salah kurang dimensi — E[R/S] n=120 ≈ 12.5 (bukan ≈0.5) → H selalu clamp 0 saat koreksi ON → lengan Hurst filter P2a jadi no-op. Jangan aktifkan `InpHurstBiasCorrection` di build lama; update ke v1.37 dulu.

**P2b — OLS Hedge** (`InpHedgeMode=HEDGE_OLS_PRICE`): hedge ratio dari regresi Overlay=α+β·Main. β = Cov/Var. `g_hedgeRatio = (csM/csO)/β`. Valid bila β ∈ [InpOLSMin, InpOLSMax] dan sample ≥ InpOLSMinBars; else fallback CONTRACT_VALUE. PIPE master tak punya history Overlay lokal → langsung fallback (warning throttle).

**P3 — Shadow Execution** (`InpShadowMode`): paper trade parallel. FSM jalan penuh tapi Open/Close hanya log CSV (mirror=false) atau paper+fall-through ke real (mirror=true). Persist state virtual lintas restart. Publish GV untuk IND panel. Lihat Section 8.

**P4 — Aggregate Risk** (`InpMaxAggLotsMain`/`InpMaxAggNotionalUSD`/`InpDDBrakePct`): multi-pair cross-instance. Heartbeat file `HB_Agg_<magic>.agg` di FILE_COMMON. Gate entry bila total lots/notional melebihi limit, atau DD > pct dari equity peak. Lihat Section 9.

**P5 — Loss-Aware Cooldown + Liquidity** (`InpLossCooldownMult`/`InpMaxSpreadPts`/`InpMinTickVolume`): pengali cooldown setelah trade rugi. Blok bila spread Main > limit atau tick volume < limit.

### 3.8 Mode operasi (ringkas)

| Dimensi | Mode | Perilaku |
|---|---|---|
| DataSource | DATA_LOCAL | Kaki Main+Overlay dieksekusi broker lokal (CTrade sync) |
| | DATA_PIPE | Master kaki Main lokal + CMD pipe ke slave; slave eksekusi Overlay di broker-2 (async FSM). Tidak didukung tester. |
| Side | SIDE_MAIN (master) | Eksekusi Main, kirim CMD, master session id |
| | SIDE_OVERLAY (slave) | Eksekusi Overlay via CMD master, OnTimer poll pipe |
| Live vs Tester | Live | Prioritas reuse IND visual; fallback iCustom bila tak ada |
| | Tester | Bypass FindChartIndicatorHandle, fallback iCustom pakai input backtest EA |
| Shadow | false | Live trade penuh (broker + pipe) |
| | true (paper-only) | FSM jalan, Open/Close hanya log CSV |
| | true + mirror | Paper log + fall-through ke real broker (kaki Main lokal) |

### 3.9 Dependensi

- `<Trade/Trade.mqh>` — CTrade
- `<Trade/SymbolInfo.mqh>` — CSymbolInfo
- Win32: kernel32.dll (named pipe), ntddll.dll (RtlGetLastWin32Error)
- MQL5 API: PositionGetTicket/SelectByTicket, ChartIndicatorGet/Name/Total, GlobalVariable, FileOpen/Write/Read/Seek/Find, iTime/iVolume/CopyBuffer/CopyClose, MQLInfoInteger(MQL_TESTER), ChartID, GetTickCount64

### 3.10 Konstanta EA

```
INDI_NAME          = "HybridBasis_Ind"
HB3_PIPE_PREFIX    = "\\.\\pipe\\MQL5_HB3_"
HB3_PIPE_MAGIC     = 0x48423354   ("HB3T")
HB3_PIPE_VERSION   = 3
HB3_PACKET_BYTES   = 104
HB3_CMD            = OPEN=0, CLOSE=1, ACK=2, SPEC=3, PING=4, STATE=5
HB3_STATE          = FLAT=0, POS_SELL=1, POS_BUY=2
EXPIRED_DATE_STRING = "2026.12.31 23:59"
HB_STATE_VERSION   = 1
HB_SHADOW_STATE_VERSION = 1
```

---

## 4. Pemasangan Live (mode normal)

Mode normal = DATA_LOCAL, 1 broker, 2 simbol (mis. USOIL + USOILZ6). Single source of truth = IND chart.

### 4.1 Prasyarat

- MetaTrader 5 + MetaEditor
- **Allow DLL imports** ON (Tools → Options → Expert Advisors → "Allow DLL imports"). Wajib: Win32 named pipe (PIPE mode) + Win32 error diagnostik.
- 2 simbol cointegrated tersedia di Market Watch (contoh: USOIL, USOILZ6)
- Broker mendukung `SYMBOL_FILLING_MODE` FOK/IOC/RETURN (EA pilih otomatis via `GetSupportedFilling`)

### 4.2 Langkah pemasangan (urutan penting)

**Langkah 1 — Pasang IND dulu (single source of truth)**

1. Buka chart USOIL (atau simbol Main) di timeframe pilihan (mis. M1, M5).
2. Navigator → Indicators → HybridBasis_Ind → drag ke chart.
3. Set input IND (lihat Section 5 untuk detail):
   - **SUMBER DATA**: `InpDataSource=DATA_LOCAL`, `InpMainSymbol=""` (kosong = USOIL), `InpOverlaySymbol="USOILZ6"` (wajib di LOCAL).
   - **PERHITUNGAN BASIS**: `InpPriceMode=PRICE_MID`, `InpMAPeriod=120`, dll (parameter analitik).
   - **METODE BAND**: `InpBandMethod=BAND_ASYMMETRIC`, `InpBandMultiplier=2.0`, dll.
   - **SINYAL MEAN REVERSION**: `InpEnableSignals=true`, `InpConfirmationBars=1`, `InpCooldownBars=3`.
   - **SHADOW PANEL**: `InpShowShadowPanel=true`, `InpShadowMagic=0` (auto-discover).
4. OK. IND tampil di sub-window: 4 plot (Basis color-line, MA, Resistance, Support) + panel utama.

**Langkah 2 — Pasang EA di chart yang sama**

1. Navigator → Expert Advisors → HybridBasis_EA → drag ke chart USOIL.
2. Set input EA (lihat Section 6):
   - **Common tab**: ✅ "Allow DLL imports" (jika belum global).
   - **SUMBER DATA**: `InpDataSource=DATA_LOCAL`, `InpMainSymbol=""`, `InpOverlaySymbol="USOILZ6"` — **harus sama persis dgn IND**.
   - **IDENTITAS MAGIC**: `InpMagicOverride=0` (auto unik per ChartID, 52-bit).
   - **GATE ARAH EKSEKUSI**: `InpPriceMode=PRICE_MID` — **harus sama dgn IND**.
   - **PARAMETER INDIKATOR (KHUSUS BACKTEST)**: biarkan default (tak dipakai di Live dgn IND visual).
   - **EKSEKUSI**: `InpHedgeMode=HEDGE_CONTRACT_VALUE`, `InpLotSize=0.01`.
   - **SHADOW EXECUTION**: bila ingin paper trade dulu: `InpShadowMode=true`, `InpShadowMirror=false`. Bila ingin live: `InpShadowMode=false`.
3. OK. EA attach.

**Langkah 3 — Verifikasi log (tab Experts)**

Log seharusnya menunjukkan:
```
HybridBasis_EA: ℹ Mode: MASTER | DataSource=DATA_LOCAL | SyncKey=KeyEA
HybridBasis_EA: ℹ️ [Magic] ChartID=<id> | Override=0 | Magic=<52-bit> | StateFile=HBState_<magic>.state
HybridBasis_EA: ✅ Reuse IND chart | handle=<h> | single instance (visual=eksekusi)
HybridBasis_EA: 📋 Checklist IND chart (harus konsisten dgn EA):
   DataSource=DATA_LOCAL | MySide=MAIN | SyncKey=KeyEA
   MainSymbol=USOIL | OverlaySymbol=USOILZ6 | PriceMode=0 (gate arah EA)
HybridBasis_EA: ✅ HybridBasis_EA v1.37 OnInit | Main=USOIL | Overlay=USOILZ6 | Magic=<X>
```

Log IND (tab Experts):
```
HybridBasis_Ind: 🎭 Shadow Panel: InpShadowMagic=0 → auto-discover dari EA v1.33+ ...
HybridBasis_Ind: ✅ Shadow Panel terhubung ke EA v1.29+ (magic=<X>)
```

Bila log `✅ Reuse IND chart` muncul → EA pakai IND visual (single source of truth aktif). Bila `⚠️ IND chart tak ditemukan → fallback iCustom` → user lupa pasang IND, atau IND belum selesai loading (EA retry 60s).

**Langkah 4 — Verifikasi visual**

- IND sub-window: 4 plot tampil, panel utama 10 baris (Main/Overlay/Basis/Contango/Backwardation/LastSignal/Pos/Warmup/BandMethod/HistStatus).
- Shadow panel (di bawah panel utama, offset 11×18): `🎭 SHADOW MONITOR [magic=<X> (auto)]` + Mirror/PnL/W/L/WR/PF/Gross/InPos/Entry/Exit/Trades.
- Panel menunjukkan status: FLAT (belum entry), atau SELL/BUY (posisi terbuka).

### 4.3 Multi-instance (multi-chart)

Untuk menjalankan beberapa pasangan sekaligus (mis. USOIL+USOILZ6, WTI+WTI_Z6, dll):

1. Buka chart untuk masing-masing pasangan (Main symbol).
2. Pasang IND + EA di tiap chart, dgn `InpMainSymbol`/`InpOverlaySymbol` sesuai pasangan.
3. Magic auto-unik per ChartID (52-bit) → nol tabrakan antar instance.
4. Shadow panel IND di tiap chart auto-dapat magic spesifik chart itu (via marker GV ChartID) → nol cross-chart confusion.
5. Bila ingin aggregate risk lintas pasangan: aktifkan P4 (Section 9) dgn `InpAggUseCommonFolder=true` supaya heartbeat cross-terminal.

### 4.4 Order pemasangan alternatif (bila EA attach sebelum IND)

Bila user attach EA dulu, lalu attach IND setelahnya:
- EA OnInit → `FindChartIndicatorHandle` gagal (IND belum ada) → fallback iCustom spawn IND default config. Log `⚠️ IND chart tak ditemukan → fallback iCustom`.
- Setelah user attach IND visual, EA `TryReuseChartIndicator` (tiap 60s) akan deteksi IND visual → release fallback iCustom → switch ke IND visual. Log `✅ Switched ke IND visual chart`.
- **Disarankan**: pasang IND dulu untuk konsistensi konfigurasi (single source of truth sejak awal).

---

## 5. Panduan Parameter IND (49 input, 12 group)

Setiap group dijelaskan: tujuan, parameter, nilai default, rekomendasi kontekstual.

### Group 1 — SUMBER DATA (3 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpDataSource` | ENUM_DATA_SOURCE | `DATA_LOCAL` | LOCAL=1 broker 2 simbol, PIPE=2 broker |
| `InpMainSymbol` | string | `""` | Main leg. Kosong = chart symbol. Contoh: USOIL |
| `InpOverlaySymbol` | string | `""` | Overlay leg. Wajib di LOCAL. Contoh: USOILZ6 |

**Rekomendasi**: LOCAL untuk single broker (umum). PIPE untuk arbitrase 2 broker (butuh 2 terminal MT5, master+slave). Basis = Overlay − Main.

### Group 2 — KONEKSI 2 BROKER / PIPE mode (6 input)

Hanya relevan bila `InpDataSource=DATA_PIPE`. Di LOCAL, diabaikan.

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpSyncKey` | string | `"KeyInd"` | Key sinkronisasi pipe. **Harus sama** di IND master+slave. Hanya [a-zA-Z0-9-_] |
| `InpMySide` | ENUM_BASIS_SIDE | `SIDE_MAIN` | MAIN=master, OVERLAY=slave |
| `InpMaxDataDelay` | int | `5` | Max delay data peer (detik) sebelum dianggap stale |
| `InpMaxTickAgeSec` | int | `0` | Max umur tick market (detik); 0=nonaktif |
| `InpClockSkewTolSec` | int | `3600` | Toleransi skew jam (detik) antar broker |
| `InpMaxTickDeltaMs` | int | `0` | Max selisih waktu tick main↔overlay (ms); 0=nonaktif |

**Rekomendasi**: SyncKey konsisten master+slave (mis. "MyPair01"). MaxDataDelay 5 detik cukup untuk network normal. ClockSkew 3600 (1 jam) toleransi zona waktu berbeda.

### Group 3 — PANEL & METRIK (10 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpShowPanel` | bool | `true` | Tampilkan panel teks |
| `InpPanelTarget` | ENUM_PANEL_TARGET | `PANEL_MAIN` | Lokasi: MAIN chart, sub-WINDOW, atau BOTH |
| `InpFontSize` | int | `12` | Ukuran font panel |
| `InpPanelX` | int | `15` | Offset X (pixel) |
| `InpPanelY` | int | `80` | Offset Y (pixel) |
| `InpColorContango` | color | `clrLimeGreen` | Warna basis > 0 (overlay > main) |
| `InpColorBackwardation` | color | `clrRed` | Warna basis < 0 |
| `InpMAColor` | color | `clrYellow` | Warna MA |
| `InpResistanceColor` | color | `clrDodgerBlue` | Warna band atas |
| `InpSupportColor` | color | `clrMagenta` | Warna band bawah |

**Rekomendasi**: PanelTarget=PANEL_MAIN (panel di chart utama, mudah baca). FontSize 10-14 tergantung resolusi monitor.

### Group 4 — RENDER GRAFIK BASIS (4 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpRenderMode` | ENUM_RENDER_MODE | `RENDER_PLOT` | PLOT=bar-based, OBJECT=sub-second trend, BOTH=hybrid |
| `InpLineWidth` | int | `2` | Lebar garis basis (mode object/both) |
| `InpChartSampleSec` | int | `1` | Interval sampling basis (detik, mode object/both) |
| `InpMaxSamples` | int | `900` | Max sample ring buffer (cap) |

**Rekomendasi**: RENDER_PLOT untuk M1+ timeframe (cukup 1 sample/bar). RENDER_OBJECT/RENDER_BOTH untuk tick-level detail (M1 dgn sub-second sampling), butuh lebih CPU. MaxSamples 900 = 15 menit history ring (1 detik interval).

### Group 5 — PERHITUNGAN BASIS (4 input) — paling kritis

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpPriceMode` | ENUM_PRICE_MODE | `PRICE_MID` | Gate arah: 0=mid, 3=main bid/overlay ask, 4=main ask/overlay bid |
| `InpUsePercentage` | bool | `false` | Basis sebagai % dari main price (bukan harga absolut) |
| `InpMAPeriod` | int | `120` | MA window basis (simple MA) |
| `InpMinValidSamples` | int | `0` | Min sample sebelum band valid; 0=langsung |

**Rekomendasi kontekstual**:
- `PriceMode`: PRICE_MID untuk pair simetris. PRICE_MAIN_BID_OVERLAY_ASK untuk pasangan buy Main sell Overlay (entry short basis). PRICE_MAIN_ASK_OVERLAY_BID untuk sebaliknya. **Wajib sama dgn EA** (gate arah eksekusi).
- `UsePercentage`: false (default) untuk pair harga absolut (USOIL vs USOILZ6 — basis = selisih harga). true untuk pair berbeda skala (mis. SPX vs VIX — basis = % perubahan).
- `MAPeriod`: 120 (default) untuk M1 = 2 jam history. M5: 120 = 10 jam. M15: 120 = 30 jam. Tune via optimization tester.
- `MinValidSamples`: 0 = langsung valid (berbahaya di awal, band sempit). Rekomendasi 20-30 untuk stabilitas awal.

### Group 6 — METODE BAND (1 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpBandMethod` | ENUM_BAND_METHOD | `BAND_ASYMMETRIC` | 0=asymmetric std-dev, 1=adaptive vol, 2=quantile |

**Rekomendasi kontekstual**:
- `BAND_ASYMMETRIC`: paling sederhana, K×stdUp/K×stdDown. Cocok untuk pair dgn distribusi residual simetris.
- `BAND_ADAPTIVE`: K adaptif vol (K = base × R^β, R=σ_fast/σ_slow). Band melebar saat vol naik (WIDEN) atau mengetat (TIGHTEN). Cocok untuk pair dgn vol regime shifting.
- `BAND_QUANTILE`: kuantil residual (Q95/Q05). Non-parametrik, robust terhadap outlier. Cocok untuk pair dgn distribusi heavy-tail. Butuh ≥ 20 sample (MIN_QUANTILE_SAMPLES).

### Group 7 — ASYMMETRIC BAND (1 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpBandMultiplier` | double | `2.0` | K multiplier std-dev (hanya BAND_ASYMMETRIC) |

**Rekomendasi**: 1.5-3.0. K=2.0 ≈ 95% confidence interval (asumsi normal). K kecil = sinyal lebih sering (band sempit), K besar = sinyal lebih jarang tapi lebih akurat. Tune via optimization tester.

### Group 8 — ADAPTIVE BAND (6 input) — hanya BAND_ADAPTIVE

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpAdaptiveBeta` | double | `0.5` | Eksponen sensitivitas vol (R^β) |
| `InpAdaptiveKMin` | double | `1.0` | Batas bawah K adaptif |
| `InpAdaptiveKMax` | double | `3.0` | Batas atas K adaptif |
| `InpVolFastPeriod` | int | `10` | Vol fast (σ_fast) |
| `InpVolSlowPeriod` | int | `50` | Vol slow (σ_slow) |
| `InpAdaptiveDir` | ENUM_ADAPTIVE_DIR | `ADAPTIVE_WIDEN` | WIDEN=K naik saat vol naik, TIGHTEN=K turun |

**Rekomendasi**: Beta 0.5 default (sqrt vol). K range [1.0, 3.0] untuk constrain adaptive. VolFast 10, VolSlow 50 (Rasio 5:1). WIDEN default (band lebar saat vol tinggi = kurang sinyal). TIGHTEN untuk strategi momentum (band mengetat saat vol tinggi = sinyal lebih sering saat volatile).

### Group 9 — QUANTILE BAND (3 input) — hanya BAND_QUANTILE

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpQuantileWindow` | int | `120` | Window hitung kuantil |
| `InpUpperQuantile` | double | `0.95` | Kuantil atas (Q95) |
| `InpLowerQuantile` | double | `0.05` | Kuantil bawah (Q05) |

**Rekomendasi**: Window 120 (default, = MA period). Upper 0.95, Lower 0.05 (default, 5% tail). Untuk lebih konservatif: 0.97/0.03. Untuk lebih agresif: 0.90/0.10. Butuh ≥ MIN_QUANTILE_SAMPLES (20).

### Group 10 — HISTORY LOCAL (2 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpFillLocalHistory` | bool | `true` | Pre-fill buffer dari CopyRates saat init |
| `InpHistoryBars` | int | `0` | Jumlah bar history; 0=semua |

**Rekomendasi**: true untuk backtest visual (band langsung tampil di history). HistoryBars 0 = semua (mungkin lambat di M1 jangka panjang). Bila hanya live: false (lebih cepat init, tapi band kosong sampai cukup sample).

### Group 11 — SINYAL MEAN REVERSION (7 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpEnableSignals` | bool | `true` | Aktifkan sinyal mean-reversion |
| `InpPipeWarmupBars` | int | `120` | Warmup bars sebelum sinyal aktif |
| `InpConfirmationBars` | int | `1` | Bar konfirmasi armed → entry |
| `InpArmedExpiryBars` | int | `0` | Expiry armed (0=tak expire) |
| `InpCooldownBars` | int | `3` | Cooldown setelah exit |
| `InpLogSignals` | bool | `false` | Print sinyal ke tab Experts |
| `InpShowSignalPanel` | bool | `true` | Tampilkan status sinyal di panel |

**Rekomendasi**: Warmup 120 (= MA period) supaya MA stabil sebelum sinyal. Confirmation 1 (1 bar konfirmasi — anti false break). Cooldown 3 (3 bar setelah exit, anti re-entry beruntun). LogSignals true untuk debugging awal.

### Group 12 — SHADOW PANEL (2 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpShowShadowPanel` | bool | `true` | Tampilkan tab Shadow (baca GV EA) |
| `InpShadowMagic` | long | `0` | Magic EA shadow; 0=auto-discover via marker GV |

**Rekomendasi**: ShowShadowPanel true (default). ShadowMagic **0** (auto-discover — EA v1.33+ publish marker GV `HB_Shadow_EA_ChartID_<chartId>` → IND baca via ChartID sendiri → nol input manual). Bila user ingin override manual: set = magic EA (lihat log EA `Magic=<X>`).

---

## 6. Panduan Parameter EA (63 input, 14 group)

### Group 1 — SUMBER DATA (3 input)

Sama persis dgn IND Group 1. **Wajib konsisten** dgn IND (DataSource, MainSymbol, OverlaySymbol). EA pakai ini untuk resolve simbol broker + iCustom fallback.

### Group 2 — KONEKSI 2 BROKER (2 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpSyncKey` | string | `"KeyEA"` | Key bridge pipe. **Bedakan** dari IND SyncKey (EA pakai suffix `_EA` di fallback supaya pipe name tak collide dgn visual IND) |
| `InpMySide` | ENUM_BASIS_SIDE | `SIDE_MAIN` | MAIN=master, OVERLAY=slave |

**Rekomendasi**: SyncKey="KeyEA" default. Bila user punya multiple pair, pakai key unik per pair (mis. "PairUSOIL_EA"). MySide=SIDE_MAIN di chart Main, SIDE_OVERLAY di chart broker-2.

### Group 3 — IDENTITAS MAGIC (1 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpMagicOverride` | long | `0` | 0=auto unik per ChartID (52-bit hash), selain itu=magic manual |

**Rekomendasi**: **0** (auto) untuk multi-instance (nol tabrakan). Manual hanya bila user ingin magic fixed (mis. untuk audit trail EA tracker). **Penting**: bila manual dan `InpShadowMode=true`, jangan pakai magic ≥ 2^52 (4503599627370496) — precision loss di GV double → IND auto-discover gagal. **v1.36**: EA fail-early (`INIT_PARAMETERS_INCORRECT`) bila `InpShadowMode=true && g_magic >= 2^52` — sebelumnya hanya warning, sekarang EA menolak init supaya user langsung sadar.

### Group 4 — GATE ARAH EKSEKUSI (1 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpPriceMode` | ENUM_PRICE_MODE | `PRICE_MID` | Gate arah eksekusi EA. **Wajib sama** dgn IND InpPriceMode |

**Rekomendasi**: Sama dgn IND. Mismatch → EA eksekusi arah berbeda dari sinyal IND → loss. EA `PrintIndConfigChecklist` akan cetak ekspektasi — cocokkan dgn IND chart.

### Group 5 — PARAMETER INDIKATOR (KHUSUS BACKTEST) (14 input, v1.35)

Group baru v1.35. **Hanya dipakai saat fallback iCustom**: (a) Strategy Tester, atau (b) Live tanpa IND visual. Di Live dgn IND visual → **diabaikan** (single source of truth = IND chart).

| Parameter | Tipe | Default | Mapping IND |
|---|---|---|---|
| `InpUsePercentage` | bool | `false` | IND G5 |
| `InpMAPeriod` | int | `120` | IND G5 |
| `InpMinValidSamples` | int | `0` | IND G5 |
| `InpBandMethod` | ENUM_BAND_METHOD | `BAND_ASYMMETRIC` | IND G6 |
| `InpBandMultiplier` | double | `2.0` | IND G7 |
| `InpAdaptiveBeta` | double | `0.5` | IND G8 |
| `InpAdaptiveKMin` | double | `1.0` | IND G8 |
| `InpAdaptiveKMax` | double | `3.0` | IND G8 |
| `InpVolFastPeriod` | int | `10` | IND G8 |
| `InpVolSlowPeriod` | int | `50` | IND G8 |
| `InpAdaptiveDir` | ENUM_ADAPTIVE_DIR | `ADAPTIVE_WIDEN` | IND G8 |
| `InpQuantileWindow` | int | `120` | IND G9 |
| `InpUpperQuantile` | double | `0.95` | IND G9 |
| `InpLowerQuantile` | double | `0.05` | IND G9 |

Catatan: `InpPriceMode` (G5 IND) tidak duplikat — reuse dari Group 4 (GATE ARAH).

**Rekomendasi**: Di Live dgn IND visual → biarkan default (diabaikan). Di Strategy Tester → set sesuai skenario optimization (lihat Section 7). Di Live tanpa IND visual (jarang) → set sama dgn yang akan dipasang di IND chart nantinya (sinkron manual).

### Group 6 — SINYAL MEAN REVERSION (5 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpEnableSignals` | bool | `true` | Aktifkan sinyal EA (mirror IND G11) |
| `InpPipeWarmupBars` | int | `120` | Warmup bars |
| `InpConfirmationBars` | int | `1` | Konfirmasi bar |
| `InpArmedExpiryBars` | int | `0` | Expiry armed (0=disable) |
| `InpCooldownBars` | int | `3` | Cooldown setelah exit |

**Rekomendasi**: Sama dgn IND G11. Bila beda → sinyal IND tampil tapi EA tak eksekusi (atau sebaliknya) → inconsistent. Untuk konsistensi: set identik dgn IND.

### Group 7 — Z-SCORE STOP-LOSS / P1 (3 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpZScoreStopLoss` | double | `0.0` | 0=disabled. Suggested 4.5. Proteksi structural break |
| `InpZScoreLookback` | int | `60` | Window rolling stdDev residual |
| `InpZScoreMinBars` | int | `60` | Min bars sebelum z-stop aktif |

**Rekomendasi**: Mulai 0 (disabled) untuk baseline. Aktifkan 4.5 (≈ 99.99% confidence) untuk proteksi extreme. Lookback 60 (1 jam di M1). MinBars 60 (sama dgn lookback, supaya stdDev stabil).

### Group 8 — FILTER MEAN-REVERSION / P2a (6 input, v1.36)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpUseMRFilter` | bool | `false` | Blok entry jika non-mean-reverting |
| `InpADFThreshold` | double | `-2.86` | Kritis 5% DF(0) MacKinnon |
| `InpHurstThreshold` | double | `0.55` | Blok jika H > threshold (trending). v1.36: default naik 0.5→0.55 (kompensasi bias single-block R/S) |
| `InpHurstBiasCorrection` | bool | `false` | v1.36: Anis-Lloyd bias correction. true=kurangi bias statistik H sebelum compare threshold. Default false (backward compatible) |
| `InpMRFilterLookback` | int | `120` | Window residual DF & Hurst |
| `InpMRFilterMinBars` | int | `120` | Min bars sebelum filter aktif |

**Rekomendasi**: false (default) untuk baseline. Aktifkan bila pair cointegration tak stabil (regime shifting). ADF -2.86 (5% significance). Hurst 0.55 (v1.36 — naik dari 0.5 untuk kompensasi bias single-block R/S pada sampel kecil; H<0.5 = mean-reverting, H>0.5 = trending). **v1.36**: bila sampel kecil (N<200) dan H di 0.50-0.65, aktifkan `InpHurstBiasCorrection=true` untuk koreksi Anis-Lloyd (hindari false-positive trending). **v1.37**: formula koreksi sudah di-fix ke domain log — saran ini aman diikuti pada build v1.37+; jangan aktifkan di build v1.36 lama (lihat §3.7). Lookback 120 (= MA period).

### Group 9 — EKSEKUSI (6 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpHedgeMode` | ENUM_HEDGE_MODE | `HEDGE_CONTRACT_VALUE` | 0=fixed, 1=contract value, 2=dynamic, 3=OLS price |
| `InpFixedRatio` | double | `1.0` | Ratio fixed (saat HEDGE_FIXED) |
| `InpLotSize` | double | `0.01` | Lot kaki Main |
| `InpSlippage` | ulong | `10` | Slippage (points) |
| `InpLegTimeoutMs` | int | `800` | Timeout leg async (PIPE mode) |
| `InpAllowAveraging` | bool | `false` | Izinkan averaging (entry arah sama saat sudah in-pos) |

**Rekomendasi kontekstual**:
- `HedgeMode`: HEDGE_CONTRACT_VALUE default (vpu ratio — paling robust untuk pair futures). HEDGE_FIXED untuk ratio known (mis. 1:1 untuk identical contract). HEDGE_DYNAMIC untuk tick value berubah (live recompute). HEDGE_OLS_PRICE untuk statistical hedge (β regression — paling akurat bila cointegration kuat).
- `LotSize`: 0.01 (micro) untuk awal. Scale up setelah valid.
- `AllowAveraging`: false (default, anti martingale). true bila ingin averaging down (high risk).

### Group 10 — OLS HEDGE / P2b (4 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpOLSLookback` | int | `120` | Window regresi OLS harga level |
| `InpOLSMin` | double | `0.3` | β min — fallback CONTRACT_VALUE bila di luar |
| `InpOLSMax` | double | `3.0` | β max — fallback CONTRACT_VALUE |
| `InpOLSMinBars` | int | `30` | Min sampel sebelum β valid |

**Rekomendasi**: Hanya relevan bila `InpHedgeMode=HEDGE_OLS_PRICE`. Lookback 120 (= MA period). β range [0.3, 3.0] (bila β di luar, pair tak cointegrated kuat → fallback contract value). MinBars 30 (cukup sample untuk regresi stabil).

### Group 11 — SHADOW EXECUTION / P3 (7 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpShadowMode` | bool | `false` | true=paper trade (log CSV only) |
| `InpShadowLogFile` | string | `""` | CSV file; kosong=auto `HB_Shadow_<magic>.csv` |
| `InpShadowResetCSV` | bool | `false` | Header ditulis ulang tiap restart |
| `InpShadowMirror` | bool | `false` | Mirror sinyal shadow ke real broker |
| `InpShadowStateFile` | string | `""` | State file; kosong=auto `HB_Shadow_<magic>.state` |
| `InpShadowPersistState` | bool | `true` | Persist state virtual lintas restart |
| `InpShadowRefreshTick` | int | `10` | Interval publish GV (tick count) |

**Rekomendasi**: Lihat Section 8 untuk workflow lengkap. Untuk awal: ShadowMode=true, Mirror=false (pure paper — validasi strategi). Setelah yakin: ShadowMode=true, Mirror=true (paper+real). Setelah konsisten: ShadowMode=false (live penuh). RefreshTick 10 (publish GV tiap 10 tick — balance responsiveness vs CPU).

### Group 12 — MULTI-PAIR AGGREGATE RISK / P4 (6 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpMaxAggLotsMain` | double | `0.0` | 0=disabled; max total lots Main across instances |
| `InpMaxAggNotionalUSD` | double | `0.0` | 0=disabled; max total notional USD |
| `InpDDBrakePct` | double | `0.0` | 0=disabled; blok entry jika DD > pct dari peak |
| `InpDDBrakeBars` | int | `10` | Berapa bar blok entry setelah DD trigger |
| `InpAggRefreshSec` | int | `5` | Interval refresh aggregate risk (detik) |
| `InpAggUseCommonFolder` | bool | `true` | FILE_COMMON (cross-terminal) vs Files/ lokal |

**Rekomendasi**: Lihat Section 9. Untuk awal: semua 0 (disabled). Aktifkan bila multi-instance jalan. MaxAggLotsMain = total lot toleransi (mis. 0.5 = 5 micro instance × 0.01, atau 1 instance × 0.5). MaxAggNotionalUSD = notional USD (mis. 10000). DDBrakePct 10-20 (stop bila DD > 10-20% dari peak). AggUseCommonFolder true (cross-terminal — untuk 2 broker).

### Group 13 — FILTER SINYAL / P5 (3 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpLossCooldownMult` | double | `0.0` | 0=off; pengali cooldown setelah trade rugi |
| `InpMaxSpreadPts` | int | `0` | 0=off; blok bila spread Main > ini |
| `InpMinTickVolume` | long | `0` | 0=off; blok bila tick volume Main < ini |

**Rekomendasi**: LossCooldownMult 2-3 (cooldown 2-3× normal setelah loss — anti revenge trading). MaxSpreadPts 5-20 (tergantung instrumen — blok saat illiquid). MinTickVolume 100-1000 (blok saat low liquidity).

### Di luar group (2 input)

| Parameter | Tipe | Default | Penjelasan |
|---|---|---|---|
| `InpBridgePollMs` | int | `250` | Poll interval slave (PIPE mode OnTimer) |
| `InpTPpoints` | double | `0` | TP (points); 0=disabled |

**Rekomendasi**: BridgePollMs 250 (4 Hz) cukup untuk slave responsiveness. TPpoints 0 (disabled — exit via cross-MA, bukan TP fixed).

---

## 7. Workflow Backtest & Optimization (Strategy Tester)

### 7.1 Prasyarat

- Strategy Tester MT5 (Ctrl+R)
- EA = HybridBasis_EA v1.37
- IND = HybridBasis_Ind v2.12 (auto-loaded via `#property tester_indicator` implicit)
- Mode: `Single currency` atau `Custom` (untuk multi-symbol)
- DataSource: **DATA_LOCAL** wajib (DATA_PIPE ditolak di tester — `INIT_FAILED`)

### 7.2 Single run (validasi cepat)

1. Strategy Tester → pilih `HybridBasis_EA.mq5`.
2. Symbol: USOIL (atau Main). Timeframe: M1/M5.
3. Date range: 1 bulan history.
4. Set input EA:
   - `InpDataSource=DATA_LOCAL`, `InpMainSymbol=""`, `InpOverlaySymbol="USOILZ6"`.
   - `InpPriceMode=PRICE_MID`.
   - Group "PARAMETER INDIKATOR (KHUSUS BACKTEST)": set skenario, mis. `InpBandMethod=BAND_QUANTILE`, `InpMAPeriod=60`, `InpUpperQuantile=0.97`.
   - `InpShadowMode=false` (atau true bila ingin paper trade di tester).
5. Run. Log seharusnya:
   ```
   HybridBasis_EA: ℹ️ Tester mode → fallback iCustom pakai INPUT BACKTEST EA | BandMethod=2 MAPeriod=60 K=2.00 Quantile=0.97/0.03
   ```
6. Konfirmasi: parameter EA dipakai (bukan literal default IND). Bila log menunjukkan `BandMethod=0` padahal user set `BAND_QUANTILE` → ada bug.

### 7.3 Optimization (batch tuning parameter)

1. Strategy Tester → tab "Optimization".
2. Method: `Slow complete algorithm` ( exhaustive, untuk parameter sedikit) atau `Fast genetic based` (untuk parameter banyak).
3. Set parameter range:
   - `InpBandMultiplier`: Start=1.0, Step=0.5, Stop=3.0 (5 value).
   - `InpMAPeriod`: Start=60, Step=30, Stop=180 (5 value).
   - `InpBandMethod`: 0, 1, 2 (3 value).
   - Total: 5×5×3 = 75 runs.
4. Optimized criterion: `Complex criterion` (default) atau `Custom max`.
5. Run. Tester iterasi semua kombinasi → grafik hasil → sort by profit/Sharpe/drawdown.
6. Copy parameter optimal ke input IND chart (live) supaya single source of truth sinkron.

### 7.4 Yang bisa di-optimasi (Group 5 EA)

14 parameter analitik (Group 5 EA = IND Group 5-9):
- UsePercentage (bool — biasanya fixed per pair, tak di-opt)
- MAPeriod (int 60-240)
- MinValidSamples (int 0-30)
- BandMethod (enum 0/1/2)
- BandMultiplier (double 1.0-3.0)
- AdaptiveBeta (double 0.3-0.7)
- AdaptiveKMin (double 0.5-1.5)
- AdaptiveKMax (double 2.0-4.0)
- VolFastPeriod (int 5-20)
- VolSlowPeriod (int 30-100)
- AdaptiveDir (enum 0/1)
- QuantileWindow (int 60-240)
- UpperQuantile (double 0.90-0.99)
- LowerQuantile (double 0.01-0.10)

Plus EA risk parameter (Group 6-13) untuk optimization menyeluruh: ConfirmationBars, CooldownBars, ZScoreStopLoss, LotSize, dll.

### 7.5 Yang tak bisa di-backtest di tester

- **DATA_PIPE**: ditolak (tester tak punya 2 broker).
- **Aggregate risk P4 multi-instance**: tester jalankan 1 instance. `HB_Agg_*.agg` heartbeat tak ada peer → AggRefresh lihat 1 instance (sendiri). Untuk uji aggregate: butuh multi-terminal live.
- **Pipe housekeeping**: di-skip di tester (DATA_PIPE ditolak).
- **Visual IND chart**: tester tak load IND visual user → EA pakai fallback iCustom (bukan IND chart). Karena itu input backtest EA dipakai (bukan IND chart).

### 7.6 Sync tester → live

Setelah optimization tester dapat parameter optimal:
1. Catat nilai parameter (mis. MAPeriod=90, K=2.5, BandMethod=BAND_ADAPTIVE, AdaptiveBeta=0.6).
2. Buka IND chart live → set input IND Group 5-9 sesuai parameter optimal.
3. Buka EA chart live → biarkan Group 5 EA default (diabaikan bila IND visual ada).
4. Verifikasi: panel IND tampil dgn parameter baru, EA reuse IND visual (single source of truth sinkron).

**Penting**: EA tak auto-sync parameter tester → live (akan melanggar single source of truth). User copy manual ke IND chart.

---

## 8. Mode Shadow Execution (P3)

### 8.1 Konsep

Shadow mode = paper trade parallel. FSM jalan penuh (sinyal, entry/exit, averaging, z-stop) tapi eksekusi hanya log CSV (mirror=false) atau paper+real broker (mirror=true). Untuk validasi strategi tanpa risiko, lalu transisi bertahap ke live.

### 8.2 Workflow 3-tahap

**Tahap 1 — Pure Paper (validasi)**
- `InpShadowMode=true`, `InpShadowMirror=false`.
- FSM jalan, Open/Close hanya log CSV (`HB_Shadow_<magic>.csv`).
- Track P/L virtual: g_shadowPnL, Wins, Losses, GrossProfit, GrossLoss.
- IND shadow panel tampil: `Mirror: OFF (paper-only)`, P/L virtual, W/L, WR, PF.
- Tujuan: konfirmasi sinyal masuk akal, win rate, profit factor sebelum real money.

**Tahap 2 — Paper + Real (transisi)**
- `InpShadowMode=true`, `InpShadowMirror=true`.
- Paper log tetap jalan + fall-through ke real broker (kaki Main lokal dieksekusi).
- Mirror toggle runtime via GV `HB_Shadow_<magic>_Mirror` (override input) — bisa on/off dari panel IND tanpa restart EA.
- Di DATA_PIPE+master: slave leg tetap virtual (pipe housekeeping skip saat shadow).
- Tujuan: uji eksekusi real dgn parallel paper untuk audit.

**Tahap 3 — Live Penuh**
- `InpShadowMode=false`.
- Live trade penuh (broker + pipe).
- Shadow panel IND tampil: `Mirror: ON (paper+real)` (bila masih ada GV sisa), tapi paper trade berhenti.

### 8.3 Persistensi state virtual

`InpShadowPersistState=true` (default): state virtual (g_inSellPos, g_inBuyPos, P/L, entry price) persist ke `HB_Shadow_<magic>.state`. Lintas restart, EA resume posisi virtual. Fail-safe: bila file corrupt/version/magic mismatch → start fresh (log warning).

### 8.4 Publish GV untuk IND panel

`PublishShadowGV()` tiap `InpShadowRefreshTick` (default 10 tick) tulis 10 GV:
- `HB_Shadow_<magic>_PnL`, `_Wins`, `_Losses`, `_GrossProfit`, `_GrossLoss`, `_TradeId`, `_LastEntry`, `_LastExit`, `_InPos`, `_Mirror`.

Plus marker GV (v1.33): `HB_Shadow_EA_ChartID_<chartId> = <magic>` untuk auto-discovery IND.

OnDeinit: hapus semua 10 GV + marker (anti stale).

### 8.5 Log CSV format (22 kolom)

`ShadowLogTrade` tulis 1 baris per aksi:
```
trade_id, timestamp, action (OPEN/CLOSE), side (SELL/BUY), averaging (Y/N),
basis, ma, upper, lower, zscore, mr_H, mr_DF, mr_filter_ok,
price_main, price_overlay, lot_main, lot_overlay, hedge_ratio,
equity, magic, main_sym, overlay_sym
```

Buka di Excel/CSV viewer untuk analisis post-trade.

---

## 9. Mode Aggregate Risk (P4)

### 9.1 Konsep

Multi-pair cross-instance risk management. Bila user jalan 5 instance EA (5 pasangan berbeda), P4 membatasi total lots/notional across semua instance. Heartbeat file di FILE_COMMON (cross-terminal).

### 9.2 Aktivasi

Setidaknya satu dari:
- `InpMaxAggLotsMain > 0` (limit total lots Main)
- `InpMaxAggNotionalUSD > 0` (limit total notional USD)
- `InpDDBrakePct > 0` (DD brake)

Bila semua 0 → P4 disabled (default).

### 9.3 Heartbeat file

Setiap instance tulis `HB_Agg_<magic>.agg` (FILE_COMMON bila `InpAggUseCommonFolder=true`):
```
HBAGG|magic|main_sym|overlay_sym|lots_main|notional_usd|equity|ts_ms
```

`AggRefresh()` tiap `InpAggRefreshSec` (default 5 detik):
1. Tulis self heartbeat.
2. Scan `FileFindFirst("HB_Agg_*.agg")` → baca semua peer.
3. Sum total lots + notional + instance count.
4. Stale check: peer heartbeat > 3× refresh interval → dianggap mati (skip).

### 9.4 Gate entry

`AggEntryAllowed(addLotsMain)` return false bila:
- DD brake aktif (`g_ddBrakeLeft > 0`), atau
- Proyeksi `g_aggLotsMainAll + addLots > InpMaxAggLotsMain`, atau
- Proyeksi notional > `InpMaxAggNotionalUSD`.

Log throttle 30 detik "Entry blocked by aggregate risk".

### 9.5 DD Brake

`AggUpdateDDBrake()` pantau `g_equityPeak`. Bila DD = (peak - equity)/peak > `InpDDBrakePct` → set `g_ddBrakeLeft = InpDDBrakeBars` (default 10). Selama itu, entry baru diblok. Setelah `InpDDBrakeBars` bar lewat, brake lepas.

### 9.6 Setup multi-terminal

Untuk 2 broker (cross-terminal):
1. Semua instance set `InpAggUseCommonFolder=true`.
2. `MQL5/Files/Common/` shared across terminal di mesin yang sama.
3. Heartbeat terlihat semua instance → aggregate gate jalan lintas terminal.

Untuk 1 terminal (multi-chart di broker sama):
- `InpAggUseCommonFolder` true/false sama saja (single terminal → Common folder sama dgn Files/).

### 9.7 Limitation

- P4 baca heartbeat file, bukan posisi broker langsung. Bila instance crash tanpa OnDeinit (power off) → heartbeat stale (di-skip setelah 3× refresh). Self-correct dalam ~15 detik.
- Pure-shadow (mirror=false) dihitung sebagai exposure simulated (v1.28). Real lots di broker tetap 0, tapi P4 anggap virtual → bisa trigger gate lebih awal (konservatif).
- Tidak ada central coordinator — semua instance baca semua peer (decentralized). Nol single point of failure.

---

## 10. Mode DATA_PIPE (2 broker)

### 10.1 Konsep

Untuk arbitrase 2 broker (pair sama, harga berbeda). Master eksekusi kaki Main di broker-1, kirim CMD via Win32 named-pipe ke slave; slave eksekusi kaki Overlay di broker-2. Async FSM (v1.25) — non-blocking, anti timeout hang.

### 10.2 Prasyarat

- 2 terminal MT5 di mesin yang sama (named-pipe = local IPC).
- **Allow DLL imports** ON di kedua terminal.
- Symbol Main+Overlay tersedia di masing-masing broker (Main di master, Overlay di slave).

### 10.3 Setup master (broker-1)

1. Buka chart Main symbol di terminal-1.
2. Pasang IND: `InpDataSource=DATA_PIPE`, `InpMySide=SIDE_MAIN`, `InpSyncKey="MyPair"`.
3. Pasang EA: `InpDataSource=DATA_PIPE`, `InpMySide=SIDE_MAIN`, `InpSyncKey="MyPair"` (beda dari IND default "KeyInd" — EA pakai suffix `_EA` di fallback, tapi di PIPE mode langsung).
4. EA master OnInit: buat pipe server `\\.\pipe\MQL5_HB3_MyPair_M` + client `\\.\pipe\MQL5_HB3_MyPair_O`.
5. Log: `ℹ Mode: MASTER | DataSource=DATA_PIPE | SyncKey=MyPair`.

### 10.4 Setup slave (broker-2)

1. Buka chart Overlay symbol di terminal-2.
2. Pasang IND: `InpDataSource=DATA_PIPE`, `InpMySide=SIDE_OVERLAY`, `InpSyncKey="MyPair"` (sama dgn master).
3. Pasang EA: `InpDataSource=DATA_PIPE`, `InpMySide=SIDE_OVERLAY`, `InpSyncKey="MyPair"`.
4. EA slave OnInit: buat pipe server `\\.\pipe\MQL5_HB3_MyPair_O` + client `\\.\pipe\MQL5_HB3_MyPair_M`.
5. `EventSetMillisecondTimer(max(50, InpBridgePollMs))` — slave poll pipe di OnTimer.
6. Log: `ℹ Mode: SLAVE | DataSource=DATA_PIPE | SyncKey=MyPair`.

### 10.5 Alur eksekusi async (v1.25)

1. Master FSM detect sinyal → `OpenBasisPosition`:
   - Kaki Main: `CTrade.Sell/Buy` di broker-1 (sync).
   - Kaki Overlay: `PipeSendCommand(HB3_CMD_OPEN, isSell, lot, tpPoints)` → set `g_pipe.phase=PP_OPEN_SENT`, return langsung (non-blocking).
2. Slave OnTimer → `PipePollSlave` → `ProcessSlaveRxPacket` → `SlaveExecuteOpen` → `CTrade.Sell/Buy` di broker-2 → kirim `HB3_CMD_ACK` + `HB3_CMD_SPEC` (tick value/size/contract size Overlay).
3. Master OnTick → `PipePoll` → cek ack/timeout (1500 ms `REPAIR_ACK_TIMEOUT_MS`):
   - ACK OK → `HandlePipeResult` → set `g_inXPos=true`, reset armed, set cooldown.
   - Timeout/open-fail → `MasterRepairCheck` → kirim `HB3_CMD_CLOSE` repair async (5 detik retry).
4. Master detect exit → `CloseBasisPosition`:
   - Kaki Main: `CloseMagicPositions` di broker-1.
   - Kaki Overlay: `PipeSendCommand(HB3_CMD_CLOSE)` → slave `SlaveExecuteClose` di broker-2.

### 10.6 Transaction integrity

`MasterRepairCheck()` tiap 5 detik (`REPAIR_RETRY_MS`):
- Orphan Main (kaki Main ada, tapi slave state `FLAT`) → close kaki Main langsung (`CloseMagicPositions` — rollback orphan).
- Orphan slave (kaki Main kosong, tapi slave masih in-pos) → kirim `HB3_CMD_CLOSE` repair async (retry tiap `REPAIR_RETRY_MS`; ack/timeout ditangani `PipePoll` + `g_pendingSlaveClose`).

Orphan terjadi bila: pipe disconnect saat eksekusi, slave crash, network glitch. Auto-repair, nol manual intervention.

### 10.7 Limitation

- Tidak didukung Strategy Tester (tester single terminal).
- Slave butuh `HB3_CMD_SPEC` sebelum master hitung hedge ratio (tick value/size Overlay). Bila slave belum attach → master log "SPEC slave belum siap" (throttle 60s) → skip entry.
- OLS hedge (P2b) tidak bisa di PIPE master (tak punya history Overlay lokal) → fallback CONTRACT_VALUE (warning throttle).

---

## 10-bis. Mode EXTERNAL BRAIN (brain Python eksternal)

> Baru di **EA v1.38** (2026-11-19), patch **v1.38.1** (2026-11-20). Spesifikasi lengkap:
> `SPEK_Fase3a_v1.38_ExternalBrain_dan_DataFeeder.md`. Tool uji: `mock_brain.py`
> (folder dev `D:\Development\HybridBasis_Python\`, README pemetaan test R2–R8).

### 10-bis.1 Konsep

Otoritas **OPEN pindah ke brain eksternal** (Python: regime ML, XGBoost). EA menjadi
**eksekutor pasif + lapisan fail-safe**: tanpa bukti brain hidup, EA menolak entry baru
dan (setelah EMERGENCY) menutup semua posisi. FSM exit lokal (P1 z-stop, cross-MA)
tetap jalan sesuai mode.

- Default **OFF** (`InpUseExternalBrain=false`) → perilaku **identik v1.37** (audit
  default-off: semua call-site EXT ter-gate `g_extActive`).
- **EXT + ShadowMode = ditolak init** (`INIT_PARAMETERS_INCORRECT` — paper trade
  pindah ke backtest Python fase 2).
- **EXT tidak didukung Strategy Tester** (butuh Python live).

### 10-bis.2 Transport & file bridge

| Media | Arah | Isi |
|---|---|---|
| Named pipe `\\.\pipe\MQL5_HB3_<key>_<M\|O>_EXT` (duplex) | Python → EA | packet v4 160 byte: CMD PING/OPEN/CLOSE/RESET, SEQ, lot, SESSION, TXID, MAGIC52, CONFIDENCE, REGIME, BRAIN_STATUS, MODEL_VER, HB_TS_MS |
| pipe (balasan) | EA → Python | ACK: RETCODE (DONE/ERROR), REASON, FSM STATE, EXEC_VER, MAGIC52 |
| `MQL5\Files\HB_Bridge\hb.txt` | Python → EA | heartbeat 1 baris: `HBHBT\|<uptime_ms>\|<status 0-4>\|<model_ver>` — domain waktu `GetTickCount64` (PC yang sama, tahan restart tool) |
| `MQL5\Files\HB_Bridge\state_<M\|O>.csv` | EA → Python | tiap `InpBrainStateWriteSec` (default 1s): `ts_ms,in_sell,in_buy,equity,pnl_open,cooldown_left,zscore_last,mode,magic,last_ack_seq`; auto-truncate 10MB |

Packet v4: byte 0–87 **identik packet HB3 v3** (kompatibel builder lama); field EXT di
byte 88–159 (`MAGIC52@88 … REASON@128`). `EXEC_VER` ACK: 138 = v1.38, **139 = v1.38.1**
(REASON `EXEC` ditambahkan).

### 10-bis.3 Behavior matrix (B1–B3)

| Mode | Trigger | Perilaku |
|---|---|---|
| **B1 FRESH** | umur HB < `NoTradeSec` (5s) **DAN** pipe EXT terhubung | eksekusi perintah brain; fail-safe per closed-bar: hanya P1 z-stop (exit cross-MA = otoritas brain) |
| **B2 STALE** | `NoTradeSec` ≤ umur < `EmergencySec` (atau pipe putus) | **tolak OPEN**; `InpBrainFailoverExits=true` → FSM exit lokal aktif kembali (z-stop + cross-MA) |
| **B3 EMERGENCY** | umur ≥ `EmergencySec` (30s), atau HB pernah FRESH lalu hilang/dibasi | `InpBrainEmergencyMode=EMERGENCY_CLOSE_ALL` → close semua kaki milik magic ini; di-retry tiap 5s bila masih ada posisi |
| **B0 OFF** | `InpUseExternalBrain=false` | perilaku legacy penuh |

Aturan transisi (terverifikasi live 2026-11-20): **degradasi langsung** (FRESH→STALE→
EMERGENCY tanpa tenggang), **pemulihan hanya via streak FRESH 10 dtk** (anti-flap).
Init selalu mulai **STALE** (tanpa bukti HB fresh; tanpa log transisi). Init dengan
hb.txt basi (>30s) langsung STALE→EMERGENCY — brain yang pernah ada lalu mati
diperlakukan mati.

### 10-bis.4 Cross-validate gate & REASON code

Perintah OPEN brain tetap melewati gate EA (`InpBrainCrossValidate=true` + 4 sub-gate).
ACK REJECT membawa REASON:

| REASON | Nilai | Arti |
|---|---|---|
| NONE | 0 | — |
| MR / AGG / LIQ / PRICEMODE | 1–4 | gate P2a / P4 / P5 / PriceMode |
| SEQ | 5 | belum PING / SESSION baru |
| STATE | 6 | state/arah/averaging/kill-switch `InpEnableSignals=false`/**cooldown P5 aktif** (2 guard ini **tanpa log** di Experts) |
| LOT | 7 | lot invalid / > `InpBrainMaxLotMain` |
| HBSTALE | 8 | mode ≠ FRESH |
| PIPE | 9 | — |
| **EXEC** | **10** | **v1.38.1**: kegagalan eksekusi broker (market closed, invalid price…) — sebelumnya menumpuk di STATE |

Leg-2 Overlay gagal saat OPEN → **rollback leg-1 otomatis** + log eksplisit
(atomic open; terbukti saat USOILZ6 expired → ganti USOILF7).

### 10-bis.5 Idempotensi SEQ & handshake PING

- SEQ monotonik; EA menolak `seq <= lastSeq` → **ACK DONE tanpa eksekusi** (replay).
  Log `ℹ️ [EXT] SEQ replay seq=…`. **Perhatian**: seq besar (mis. 777) menaikkan
  `lastSeq` → semua seq kecil berikutnya jadi replay no-op sampai seq menyusul.
- **PING wajib** sebelum OPEN pertama / setelah brain restart (SESSION berubah →
  reset seq + wajib PING ulang).

### 10-bis.6 Input group EXTERNAL BRAIN (16 input)

| Input | Default | Fungsi |
|---|---|---|
| `InpUseExternalBrain` | false | master switch EXT |
| `InpBrainPipeKey` | "" | key pipe EXT (kosong = `InpSyncKey`) |
| `InpBrainHBFile` | HB_Bridge/hb.txt | file heartbeat |
| `InpBrainHBNoTradeSec` | 5 | umur HB maks utk FRESH |
| `InpBrainHBEmergencySec` | 30 | umur HB → EMERGENCY |
| `InpBrainEmergencyMode` | EMERGENCY_CLOSE_ALL | aksi B3 (alternatif NO_NEW) |
| `InpBrainCrossValidate` | true | master switch gate |
| `InpBrainCrossMR/Agg/Liquidity/PriceMode` | true | 4 gate (P2a/P4/P5/arah) |
| `InpBrainFailoverExits` | true | B2: FSM exit lokal aktif kembali |
| `InpBrainMaxLotMain` | 0 (off) | hard cap lot kaki Main |
| `InpBrainStateWriteSec` | 1 | interval state CSV |
| `InpBrainStateFile` | "" (auto `state_<M\|O>.csv`) | anti-collision multi-pair |
| `InpBrainPumpMs` | 200 | interval pump pipe EXT (OnTimer, ≥50) |

Catatan interaksi: `InpEnableSignals=false` di mode EXT = **kill-switch semua entry**
(brain pun ditolak, REASON STATE); fail-safe exit tetap jalan.

### 10-bis.7 Interaksi penting (hasil uji live 2026-11-19/20)

- **B1 FRESH = HB fresh DAN pipe terhubung** — proses heartbeat mandiri tanpa koneksi
  pipe TIDAK bisa memulihkan EMERGENCY (OPEN → REASON HBSTALE). Semua brain sungguhan
  harus menahan koneksi pipe + menulis HB bersamaan.
- **Cooldown P5 = `InpCooldownBars` (3) BAR** — di-set oleh CLOSE (termasuk CLOSE
  no-op saat FLAT) dan EMERGENCY CLOSE ALL. OPEN saat cooldown → REASON STATE
  senyap; tunggu ±3 menit (M1) antara close dan open.
- ACK field `state` akurat (POS_SELL/FLAT); REASON EXEC memisahkan kegagalan broker.
- Compile CLI MetaEditor **tidak** hot-reload EA yang jalan → setelah recompile,
  re-attach manual; cek versi jalan via `exec_ver` di ACK.

### 10-bis.8 Status pengujian (demo USOIL/USOILF7, 2026-11-20)

| Test | Hasil |
|---|---|
| R2 EXT on tanpa brain → STALE, pump hidup, tak crash | ✅ |
| R3 PING→OPEN→CLOSE 2 kaki | ✅ (Main 0.02 min-lot + Overlay 0.01) |
| R5 HB stop → STALE +6s → EMERGENCY +31s + CLOSE ALL → pulih FRESH +10s | ✅ presisi spek |
| R6 OPEN duplikat (averaging off) → REASON STATE | ✅ |
| R7 replay SEQ → DONE tanpa eksekusi + log | ✅ |
| R4 gate MR (kondisional pasar) / R1 tester default-off / R8 2-terminal | ⏳ |

---

## 11. Troubleshooting

### 11.1 IND tidak tampil / panel kosong

**Gejala**: IND attach tapi sub-window kosong, tak ada plot, tak ada panel.

**Penyebab umum**:
- `InpOverlaySymbol` kosong di mode LOCAL → EA/IND fail validasi.
- Simbol Overlay tidak ada di Market Watch → `SymbolSelect` fail.
- History insufficient → band kosong sampai `MinValidSamples` tercapai.

**Fix**:
- Pastikan `InpOverlaySymbol` diisi (mis. "USOILZ6").
- Klik kanan Market Watch → Show All → pastikan simbol ada.
- Tunggu beberapa menit (history fill progressif). Atau set `InpFillLocalHistory=true`, `InpHistoryBars=500` untuk pre-fill.
- Cek tab Experts untuk error spesifik.

### 11.2 EA "IND chart tak ditemukan → fallback iCustom"

**Gejala**: EA log `⚠️ IND chart tak ditemukan → fallback iCustom` padahal IND sudah attach.

**Penyebab umum**:
- EA attach sebelum IND (urutan salah).
- IND shortname tidak match prefix `"HybridBasis("` (rare — terjadi bila custom build mengubah shortname).
- Re-init timing: IND belum selesai loading saat EA OnInit.

**Fix**:
- Tunggu 60 detik. EA `TryReuseChartIndicator` auto-retry → log `✅ Switched ke IND visual chart`.
- Atau restart EA (re-attach) setelah IND tampil.
- Pasang IND dulu sebelum EA (best practice).

### 11.3 Shadow panel IND "GV belum tersedia"

**Gejala**: IND log `ℹ️ GV shadow belum tersedia (HB_Shadow_<magic>_Mirror) — akan muncul saat EA v1.29+ jalan` padahal EA aktif.

**Penyebab umum**:
- EA `InpShadowMode=false` → EA tidak publish GV shadow.
- Magic mismatch: IND cari `HB_Shadow_<bulat>_Mirror` ≠ EA publish `HB_Shadow_<asli>_Mirror` (precision loss — magic ≥ 2^52).
- `InpShadowRefreshTick` terlalu besar → GV publish jarang.

**Fix**:
- Set EA `InpShadowMode=true`.
- Set `InpMagicOverride=0` (auto, 52-bit) → magic muat presisi penuh di double. Bila manual, pastikan < 2^52 (4503599627370496). **v1.36**: EA fail-early (`INIT_PARAMETERS_INCORRECT`) bila `InpShadowMode=true && magic >= 2^52` — bukan warning lagi.
- Set `InpShadowRefreshTick=10` (default) — publish tiap 10 tick.
- Bila persist: hapus state file `HB_Shadow_<magic>.state` (Common folder) → restart EA → start fresh.

### 11.4 Compile warning "implicit conversion number→string"

**Gejala**: `HybridBasis_EA.mq5 L1586 col 56: implicit conversion from 'number' to 'string'`.

**Root cause** (v1.32→v1.33): `ChartIndicatorGet(chart, win, i)` — arg ke-3 harus **string shortname**, bukan int index. Fix v1.33: pass `nm` (string dari `ChartIndicatorName`).

**Fix**: sudah fixed di v1.33+. Bila masih ada: cek `ChartIndicatorGet` call site lain, pastikan arg ke-3 = string.

### 11.5 EA "DATA_PIPE tidak didukung di Strategy Tester"

**Gejala**: EA tester fail init dgn `❌ DATA_PIPE tidak didukung di Strategy Tester`.

**Fix**: tester hanya support DATA_LOCAL. Set `InpDataSource=DATA_LOCAL` di tester. Untuk uji DATA_PIPE: butuh 2 terminal live (master+slave).

### 11.6 Pipe collision "PIPE_BUSY 231"

**Gejala**: IND log `PIPE_BUSY 231` terus-menerus, atau EA pipe reconnect loop.

**Penyebab umum**:
- 2 instance IND dgn SyncKey sama di chart berbeda (visual + fallback iCustom).
- 2 EA dgn SyncKey sama.

**Fix**:
- EA fallback iCustom otomatis pakai SyncKey+`_EA` (v1.31) → pipe name beda dari visual IND. Pastikan v1.31+.
- Bila multi-instance dgn SyncKey sama: set SyncKey unik per instance (mis. "Pair01", "Pair02").

### 11.7 Aggregate risk blok entry terus

**Gejala**: EA log `Entry blocked by aggregate risk` setiap sinyal.

**Penyebab umum**:
- `InpMaxAggLotsMain`/`InpMaxAggNotionalUSD` terlalu kecil.
- DD brake aktif (`InpDDBrakePct` terlalu sensitif).
- Heartbeat peer stale (instance crash tanpa cleanup).

**Fix**:
- Naikkan limit atau set 0 (disabled).
- Cek tab Journal untuk "DD brake set" → turunkan `InpDDBrakePct` atau naikkan `InpDDBrakeBars`.
- Hapus `HB_Agg_*.agg` stale di Common folder → restart.

### 11.8 Magic berubah setelah restart

**Gejala**: Magic berubah tiap restart EA (padahal `InpMagicOverride=0`).

**Penjelasan**: Auto-magic = hash ChartID. ChartID stabil di profil terminal → magic stabil lintas restart. Bila berubah: profil terminal di-reset, atau chart di-recreate (close+open baru) → ChartID baru → magic baru.

**Fix**: bila ingin magic fixed: set `InpMagicOverride` manual (< 2^52). State file `HBState_<magic>.state` akan konsisten lintas restart.

### 11.9 Exp-date protection

**Gejala**: EA/IND OnInit fail dgn `CheckExpiration: EXPIRED_DATE_STRING exceeded`.

**Fix**: exp-date `2026.12.31 23:59`. Update source code: ubah `EXPIRED_DATE_STRING` ke tanggal baru, recompile. Atau hubungi author untuk update versi.

---

## 12. Version History Singkat

Versi terbaru: EA v1.38.1 + IND v2.12.

| Versi | Tanggal | Highlight |
|---|---|---|
| EA v1.38.1 | 2026-11-20 | **REASON `EXEC=10`** kegagalan eksekusi broker terpisah dari STATE (exec_ver ACK 138→139) + log rollback leg-1 eksplisit + skip log error utk `ret=10036 POSITION_CLOSED` (race kosmetik CloseMagicPositions). Live-verified: OPEN/CLOSE 2 kaki USOILF7 |
| EA v1.38 | 2026-11-19 | **Mode EXTERNAL BRAIN** (I-1..I-6): pipe EXT duplex `MQL5_HB3_<key>_<M\|O>_EXT` + packet v4 160B, heartbeat hb.txt + behavior matrix B1-B3 (5s/30s, streak pulih 10s, EMERGENCY CLOSE ALL retry 5s), cross-validate gate MR/AGG/LIQ/PriceMode + REASON, idempotensi SEQ + PING wajib (SESSION), state CSV 1s + auto-truncate, EXT+Shadow ditolak init, tidak didukung tester. Default-OFF ter-audit. Tool uji `mock_brain.py` + DataFeeder_EA v1.00 (tick CSV) |
| EA v1.37 | 2026-11-19 | **Fix formula Anis-Lloyd ke domain log**: `bias = log(E[R/S])/log(n) - 0.5` (≈0.028 @ n=120). Formula v1.36 lama `bias = E[R/S]-0.5` ≈ 12 salah kurang dimensi → H selalu clamp 0 saat koreksi ON (lengan Hurst filter P2a no-op). Verifikasi numerik: RW N=120 → H_raw 0.528, Hc_fix 0.500, Hc_bug 0.000 |
|---|---|---|
| EA v1.37 | 2026-11-19 | **Fix formula Anis-Lloyd ke domain log**: `bias = log(E[R/S])/log(n) - 0.5` (≈0.028 @ n=120). Formula v1.36 lama `bias = E[R/S]-0.5` ≈ 12 salah kurang dimensi → H selalu clamp 0 saat koreksi ON (lengan Hurst filter P2a no-op). Verifikasi numerik: RW N=120 → H_raw 0.528, Hc_fix 0.500, Hc_bug 0.000 |
| EA v1.36 | 2026-11-17 | Hurst Anis-Lloyd bias correction (InpHurstBiasCorrection) + threshold default 0.5→0.55 + log "⚠️ Area bias" + SRV_MAX_RETRIES 30 (pipe retry limit) + fail-early magic ≥ 2^52 (INIT_PARAMETERS_INCORRECT, bukan warning) |
| EA v1.35 | 2026-11-14 | 14 input "PARAMETER INDIKATOR (KHUSUS BACKTEST)" + bypass MQL_TESTER + iCustom pakai input (optimization tester) |
| EA v1.34 | 2026-11-14 | Magic 52-bit (precision fix GlobalVariable double) + warn override ≥ 2^52 |
| EA v1.33 | 2026-11-13 | Marker GV `HB_Shadow_EA_ChartID_<chartId>` untuk IND auto-discovery + fix warning compile L1586 (ChartIndicatorGet 3rd param=string) |
| IND v2.12 | 2026-11-13 | Auto-discover magic via marker GV chart-id (InpShadowMagic=0) + fix GlobalVariableGet 1-arg form |
| IND v2.11 | (sebelumnya) | Throttle log "GV belum tersedia" 60 detik (time-based, bukan boolean) + PIPE_BUSY 231 handling |
| EA v1.32 | (sebelumnya) | InpShowPanel=false di fallback (anti panel timpa) + cast eksplisit int→long |
| EA v1.31 | (sebelumnya) | SyncKey fallback +`_EA` (anti pipe collision) + TryReuseChartIndicator 60s |
| EA v1.30 | (sebelumnya) | Reuse IND visual (single source of truth) + fallback iCustom 61 argumen literal default |
| EA v1.27 | (sebelumnya) | P3 shadow execution + P4 aggregate risk + state persistensi |
| EA v1.25 | (sebelumnya) | Async pipe FSM (PP_IDLE/OPEN_SENT/CLOSE_SENT) — non-blocking |
| EA v1.21 | (sebelumnya) | PriceMode 0/3/4 (gate arah eksekusi) |

Detail lengkap per versi: lihat `CHANGELOG_v1.27.md` sampai `CHANGELOG_v1.36.md` di folder `download/`.

---

## 13. Catatan Pengembangan Lanjut

Dokumen ini menjadi **pondasi pengembangan selanjutnya**. Beberapa area yang dapat dikembangkan:

1. **Pipe protocol extension** (P3 roadmap): tambah history Overlay untuk OLS hedge di PIPE master (saat ini fallback CONTRACT_VALUE).
2. **Multi-timeframe basis**: saat ini single TF. Bisa tambah HTF filter (mis. basis M1 tapi gate dari M15 trend).
3. **Machine learning filter**: P2a MR-filter saat ini ADF+Hurst. Bisa tambah ML-based cointegration score.
4. **Central coordinator P4**: saat ini decentralized heartbeat. Bisa tambah EA "Risk Manager" terpusat yang baca semua instance.
5. **Visual IND for tester**: saat ini tester pakai fallback iCustom (no visual IND chart). Bisa tambah rendering visual di tester untuk debugging.
6. **Web dashboard**: publish GV ke MQTT/WebSocket → dashboard real-time multi-pair.

Untuk pengembangan: baca `ARCH_PROPOSAL_single_chart.md` untuk arsitektur target, dan `CHANGELOG_v1.27.md` sampai `v1.36.md` untuk konteks tiap fitur.

---

## 14. File di `download/`

| File | Deskripsi |
|---|---|
| `HybridBasis_EA.mq5` | EA v1.37 (3604 baris) — kode aktual |
| `HybridBasis_EA_v1.36.mq5` | Snapshot identik v1.36 |
| `HybridBasis_Ind.mq5` | IND v2.12 (2596 baris) — kode aktual |
| `HybridBasis_Ind_v2.12.mq5` | Snapshot identik v2.12 |
| `Kode_Penjelasan_dan_Panduan_HybridBasis.md` | Dokumen ini |
| `CHANGELOG_v1.27.md` … `CHANGELOG_v1.36.md` | Histori fix per versi (10 file) |
| `ARCH_PROPOSAL_single_chart.md` | Proposal arsitektur single-chart |

---

**Akhir dokumen** — HybridBasis IND v2.12 + EA v1.37, pondasi pengembangan selanjutnya.


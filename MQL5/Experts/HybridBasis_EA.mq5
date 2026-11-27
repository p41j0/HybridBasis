//+------------------------------------------------------------------+
//|                                               HybridBasis_EA.mq5 |
//|                                       Copyright 2026, Agus Paijo |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright   "Copyright 2026, Agus Paijo"
#property link        "https://wa.me/6287751115999"
#property version     "1.38"
#property description "HybridBasis_Ind + LOCAL / PIPE (2 broker Allow DLL imports)."

#include <Trade/Trade.mqh>
#include <Trade/SymbolInfo.mqh>

//+------------------------------------------------------------------+
//| EXPIRED DATE PROTECTION                                          |
//|   Program akan menolak inisialisasi setelah tanggal ini.         |
//|   Format: "YYYY.MM.DD HH:MM"                                     |
//+------------------------------------------------------------------+
#define EXPIRED_DATE_STRING  "2026.12.31 23:59"

//+------------------------------------------------------------------+
//| Nama file indikator (tanpa .ex5). Konstan — bukan input user.    |
//+------------------------------------------------------------------+
#define INDI_NAME "HybridBasis_Ind"

//+------------------------------------------------------------------+
//| TAHAP 3 — Win32 Named Pipe imports                               |
//|   Pattern: tiap sisi = 1 server pipe (TX) + 1 client handle (RX) |
//|   dari peer server. Pipe name: \\.\pipe\MQL5_HB3_<key>_<M|O>     |
//+------------------------------------------------------------------+
#import "kernel32.dll"
long CreateNamedPipeW(string lpName, uint dwOpenMode, uint dwPipeMode,
                      uint nMaxInstances, uint nOutBufferSize, uint nInBufferSize,
                      uint nDefaultTimeOut, long lpSecurityAttributes);
bool ConnectNamedPipe(long hNamedPipe, long lpOverlapped);
bool DisconnectNamedPipe(long hNamedPipe);
bool CloseHandle(long hObject);
long CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
                 long lpSecurityAttributes, uint dwCreationDisposition,
                 uint dwFlagsAndAttributes, long hTemplateFile);
bool ReadFile(long hFile, uchar &lpBuffer[], uint nNumberOfBytesToRead,
              uint &lpNumberOfBytesRead, long lpOverlapped);
bool WriteFile(long hFile, uchar &buffer[], uint nNumberOfBytesToWrite,
               uint &lpNumberOfBytesWritten, long lpOverlapped);
bool PeekNamedPipe(long hNamedPipe, uchar &lpBuffer[], uint nBufferSize,
                   uint &lpBytesRead, uint &lpTotalBytesAvail, uint &lpBytesLeftThisMessage);
#import
#import "ntdll.dll"
int RtlGetLastWin32Error();
#import

//--- Win32 pipe constants (mirror indikator)
#define HB3_PIPE_PREFIX          "\\\\.\\pipe\\MQL5_HB3_"
#define PIPE_ACCESS_DUPLEX       0x00000003
#define PIPE_TYPE_BYTE           0x00000000
#define PIPE_READMODE_BYTE       0x00000000
#define PIPE_NOWAIT              0x00000001
#define GENERIC_READ             0x80000000
#define GENERIC_WRITE            0x40000000
#define OPEN_EXISTING            3
#define INVALID_HANDLE_VALUE     (-1)

//--- Bridge protocol constants
#define HB3_PIPE_MAGIC           0x48423354   // "HB3T"
#ifndef M_PI
   #define M_PI                   3.14159265358979323846   // v1.36: Hurst bias correction
#endif
#define HB3_PIPE_VERSION         3
#define HB3_CMD_OPEN             0
#define HB3_CMD_CLOSE            1
#define HB3_CMD_ACK              2
#define HB3_CMD_SPEC             3
#define HB3_CMD_PING             4
#define HB3_CMD_STATE            5
#define HB3_STATE_FLAT           0
#define HB3_STATE_POS_SELL       1
#define HB3_STATE_POS_BUY        2
#define HB3_PACKET_BYTES         104
#define SRV_RECREATE_MS          500
#define SRV_MAX_RETRIES          30   // v1.36: max retry total sebelum berhenti (30 x 500ms = 15s)
#define CLI_RETRY_MS             100
#define REPAIR_RETRY_MS          5000
#define SPEC_MAX_AGE_MS          10000
#define REPAIR_ACK_TIMEOUT_MS    1500

//+------------------------------------------------------------------+
//| v1.38: EXTERNAL BRAIN — protokol pipe EXT (packet v4, 160 byte)  |
//|   Pipe EXT TERPISAH dari pipe trade v3: \\.\pipe\MQL5_HB3_       |
//|   <key>_<M|O>_EXT. Byte 0-87 identik layout v3; field brain baru |
//|   mulai offset 88. EA↔EA v3 (104 byte) TIDAK disentuh.           |
//+------------------------------------------------------------------+
#define EXT_PIPE_MAGIC           0x48423354   // "HB3T" (sama v3)
#define EXT_PIPE_VERSION         4
#define EXT_PACKET_BYTES         160
#define EXT_CMD_OPEN             0
#define EXT_CMD_CLOSE            1
#define EXT_CMD_ACK              2
#define EXT_CMD_SPEC             3   // reserved
#define EXT_CMD_PING             4
#define EXT_CMD_STATE            5   // reserved fase 1 (kanal utama = state.csv)
#define EXT_CMD_HEARTBEAT        6   // reserved (HB via file hb.txt)
#define EXT_CMD_REGIME           7   // reserved
#define EXT_OFF_MAGIC52          88   // ulong  — g_magic eksekutor
#define EXT_OFF_CONFIDENCE       96   // double — 0..1
#define EXT_OFF_REGIME           104  // uint   — 0..4 (5-class)
#define EXT_OFF_BRAINSTATUS      108  // uint   — 0 OK,1 DEGRADED,2 STARTING,3 SHUTDOWN,4 PANIC
#define EXT_OFF_MODELVER         112  // uint
#define EXT_OFF_HBTSMS           116  // ulong  — uptime ms saat brain compose
#define EXT_OFF_EXECVER          124  // uint   — versi eksekutor (139 = v1.38.1: +REASON EXEC)
#define EXT_OFF_REASON           128  // uint   — ACK reject reason
#define EXT_EXEC_VER             139
#define EXT_REASON_NONE          0
#define EXT_REASON_MR            1    // P2a gate
#define EXT_REASON_AGG           2    // P4 gate
#define EXT_REASON_LIQ           3    // P5 gate
#define EXT_REASON_PRICEMODE     4
#define EXT_REASON_SEQ           5    // belum handshake / seq
#define EXT_REASON_STATE         6    // state/magic/lot-guard
#define EXT_REASON_LOT           7    // lot invalid/cap
#define EXT_REASON_HBSTALE       8    // mode != FRESH
#define EXT_REASON_PIPE          9
#define EXT_REASON_EXEC          10   // v1.38.1 — kegagalan eksekusi broker (market closed, invalid price, dst)
#define EXT_BST_OK               0
#define EXT_BST_DEGRADED         1
#define EXT_BST_STARTING         2
#define EXT_BST_SHUTDOWN         3
#define EXT_BST_PANIC            4
#define EXT_HB_TAG               "HBHBT"      // tag baris hb.txt
#define EXT_FRESH_STREAK_MS      10000        // pemulihan mode butuh streak fresh 10 dtk
#define SRV_MAX_RETRIES_EXT      30           // hanya cap retry create pipe EXT (bukan fail-safe)
#define EXT_STATE_MAX_BYTES      10485760     // state.csv > 10MB → truncate (anti unbounded)

//+------------------------------------------------------------------+
//| ENUM (mirror HybridBasis_Ind — harus identik)                    |
//+------------------------------------------------------------------+
enum ENUM_DATA_SOURCE { DATA_LOCAL = 0, DATA_PIPE = 1 };
enum ENUM_BASIS_SIDE  { SIDE_MAIN = 0, SIDE_OVERLAY = 1 };

//--- v1.21 (v2.08): PRICE_BID/ASK dihapus. Hanya 3 mode valid:
//   MID (0), MAIN_BID_OVERLAY_ASK (3), MAIN_ASK_OVERLAY_BID (4).
//   Numeric value 0/3/4 DIPERTAHANKAN agar iCustom pass-through aligned.
enum ENUM_PRICE_MODE {
   PRICE_MID                  = 0,    // Mid (bid+ask)/2 — BUY & SELL entry 
   PRICE_MAIN_BID_OVERLAY_ASK = 3,    // Main=Bid, Overlay=Ask — BUY entry
   PRICE_MAIN_ASK_OVERLAY_BID = 4     // Main=Ask, Overlay=Bid — SELL entry
};

//--- Gate arah entri berbasis price-mode. ARMED tetap terjadi di kedua arah,
//   tapi EKSEKUSI entry diblokir bila price-mode tidak mensupport arah tersebut.
bool PriceModeAllowsEntry(bool isSellSide)
{
   switch(InpPriceMode)
   {
      case PRICE_MAIN_BID_OVERLAY_ASK: return !isSellSide;
      case PRICE_MAIN_ASK_OVERLAY_BID: return isSellSide;
      default:                         return true;
   }
}

enum ENUM_BAND_METHOD  { BAND_ASYMMETRIC = 0, BAND_ADAPTIVE = 1, BAND_QUANTILE = 2 };
enum ENUM_ADAPTIVE_DIR { ADAPTIVE_WIDEN = 0, ADAPTIVE_TIGHTEN = 1 };
enum ENUM_PANEL_TARGET { PANEL_MAIN = 0, PANEL_WINDOW = 1, PANEL_BOTH = 2 };
enum ENUM_RENDER_MODE  { RENDER_PLOT = 0, RENDER_OBJECT = 1, RENDER_BOTH = 2 };
enum ENUM_HEDGE_MODE   { HEDGE_FIXED = 0, HEDGE_CONTRACT_VALUE = 1, HEDGE_DYNAMIC = 2, HEDGE_OLS_PRICE = 3 };

//--- v1.38: EXTERNAL BRAIN (fase 3a, SPEK_Fase3a) — mode operasi brain
enum ENUM_BRAIN_EMERGENCY { EMERGENCY_CLOSE_ALL = 0, EMERGENCY_NO_NEW = 1 };
enum ENUM_BRAIN_MODE      { BM_OFF = 0, BM_FRESH = 1, BM_STALE = 2, BM_EMERGENCY = 3 };

//+------------------------------------------------------------------+
//| INPUT — MIRROR INDIKATOR (pass ke iCustom, urutan HARUS sama)    |
//|                                                                  |
//| CATATAN PENTING:                                                 |
//|   1. Urutan group & input HARUS identik dengan HybridBasis_Ind.  |
//|   2. Setiap `input group "..."` di indikator menempati 1 slot    |
//|      posisional di iCustom → EA kirim string "" per group.       |
//|   3. Total: 11 group + 47 input riil = 58 argumen iCustom.       |
//+------------------------------------------------------------------+
input group "===== SUMBER DATA ====="
input ENUM_DATA_SOURCE InpDataSource     = DATA_LOCAL;
input string           InpMainSymbol      = "";
input string           InpOverlaySymbol   = "";

input group "===== KONEKSI 2 BROKER (PIPE mode) ====="
//--- InpSyncKey/InpMySide: dipakai EA pipe HB3 (cross-broker) + fallback iCustom.
//    Delay/Tolerance/ClockSkew (MaxDataDelay/MaxTickAgeSec/ClockSkewTolSec/MaxTickDeltaMs)
//    dihapus v1.30 — itu config IND pipe, set di IND chart.
input string           InpSyncKey         = "KeyEA";
input ENUM_BASIS_SIDE  InpMySide          = SIDE_MAIN;

input group "===== IDENTITAS MAGIC ====="
// 0=auto unik per ChartID, selain itu=magic manual
input long             InpMagicOverride   = 0;

//--- v1.30 Opsi A: input analitik (UsePercentage/MAPeriod/MinValidSamples/Band*/Quantile*/
//    Adaptive*/History*) DIHAPUS dari EA — sekarang di-set di IND chart (single source
//    of truth). EA baca basis/MA/band via CopyBuffer dari IND chart. Ini menghapus
//    risiko user salah-set di EA (divergen dgn IND visual). InpPriceMode tetap (gate
//    arah eksekusi, lihat PriceModeAllowsEntry) — harus set konsisten dgn IND.
input group "===== GATE ARAH EKSEKUSI (set sama dgn IND PriceMode) ====="
input ENUM_PRICE_MODE  InpPriceMode       = PRICE_MID;

//+------------------------------------------------------------------+
//| v1.35: PARAMETER INDIKATOR (KHUSUS BACKTEST).                      |
//|   Dipakai SAAT FALLBACK iCustom (Strategy Tester ATAU Live tanpa   |
//|   IND visual chart). Di Live dgn IND visual: EA pakai konfigurasi  |
//|   IND chart (single source of truth) — input ini diabaikan.        |
//|   InpPriceMode REUSE input group GATE ARAH (atas) — tak duplikat.  |
//|   Total 14 input = 15 param IND Group 5-9 dikurangi PriceMode.     |
//|   Memungkinkan batch optimization di tester (K, MAPeriod,         |
//|   BandMethod, Quantile, Adaptive) tanpa edit kode.                |
//+------------------------------------------------------------------+
input group "===== PARAMETER INDIKATOR (KHUSUS BACKTEST) ====="
input bool              InpUsePercentage   = false;             // G5 — mode harga-absolut vs persentase
input int               InpMAPeriod        = 120;                // G5 — MA period basis
input int               InpMinValidSamples = 0;                  // G5 — min sampel sebelum band valid
input ENUM_BAND_METHOD  InpBandMethod      = BAND_ASYMMETRIC;    // G6 — metode band
input double            InpBandMultiplier  = 2.0;               // G7 — K asymmetric
input double            InpAdaptiveBeta    = 0.5;               // G8 — EMA beta adaptive
input double            InpAdaptiveKMin    = 1.0;               // G8 — K min adaptive
input double            InpAdaptiveKMax    = 3.0;               // G8 — K max adaptive
input int               InpVolFastPeriod   = 10;                // G8 — vol fast period
input int               InpVolSlowPeriod   = 50;                // G8 — vol slow period
input ENUM_ADAPTIVE_DIR InpAdaptiveDir     = ADAPTIVE_WIDEN;     // G8 — arah adaptive (WIDEN/TIGHTEN)
input int               InpQuantileWindow  = 120;               // G9 — window quantile
input double            InpUpperQuantile   = 0.95;              // G9 — upper quantile
input double            InpLowerQuantile   = 0.05;              // G9 — lower quantile

input group "===== SINYAL MEAN REVERSION ====="
input bool             InpEnableSignals    = true;
input int              InpPipeWarmupBars   = 120;
input int              InpConfirmationBars = 1;
input int              InpArmedExpiryBars  = 0;
input int              InpCooldownBars     = 3;

input group "===== Z-SCORE STOP-LOSS (P1) ====="
// 0=disabled. Suggested 4.5. Proteksi structural break
input double           InpZScoreStopLoss   = 0.0;
// window rolling stdDev residual (basis - MA)
input int              InpZScoreLookback   = 60;
// min bars elapsed sebelum z-stop aktif
input int              InpZScoreMinBars    = 60;

input group "===== FILTER MEAN-REVERSION (P2a) ====="
// false=disabled. Blok entry jika spread non-mean-reverting
input bool             InpUseMRFilter      = false;
// kritis 5% DF(0) MacKinnon. entry ditolak bila t-stat >= threshold
input double           InpADFThreshold     = -2.86;
// entry ditolak bila H > threshold (trending)
// jika InpUseMRFilter true, set 0.55 - 0.60
input double           InpHurstThreshold   = 0.55;
// v1.36: koreksi bias Anis-Lloyd (single-block R/S pada sampel kecil cenderung
//   overestimate H untuk random walk: N=120 acak sering H≈0.55 padahal H=0.5).
//   true = kurangi bias statistik sebelum compare threshold. Default false
//   (behavior v1.35 identik) agar existing user terbias.
// v1.37: formula bias di-fix ke domain log (build v1.36 lama salah kurang
//   dimensi — H selalu clamp 0 saat koreksi ON, lengan Hurst filter P2a no-op).
input bool             InpHurstBiasCorrection = false;
// window residual untuk DF & Hurst
input int              InpMRFilterLookback = 120;
// min bars elapsed sebelum filter aktif
input int              InpMRFilterMinBars  = 120;

input group "===== EKSEKUSI ====="
input ENUM_HEDGE_MODE  InpHedgeMode        = HEDGE_CONTRACT_VALUE;
input double           InpFixedRatio       = 1.0;
input double           InpLotSize          = 0.01;
input ulong            InpSlippage         = 10;
// P0a: 2500->800. Worst-case freeze diperpendek 3x; ack pipe lokal biasanya <100ms
input int              InpLegTimeoutMs     = 800;
input bool             InpAllowAveraging   = false;

input group "===== OLS HEDGE (P2b) ====="
// window regresi OLS harga level (Main->Overlay)
input int              InpOLSLookback      = 120;
// beta di bawah ini -> fallback CONTRACT_VALUE
input double           InpOLSMin           = 0.3;
// beta di atas ini -> fallback CONTRACT_VALUE
input double           InpOLSMax           = 3.0;
// min sampel sebelum beta valid
input int              InpOLSMinBars       = 30;

input group "===== SHADOW EXECUTION (P3) ====="
// false=live trade. true=paper-trade: FSM jalan penuh tapi Open/Close hanya log CSV, tidak eksekusi broker/pipe
input bool             InpShadowMode       = false;
// nama file CSV log shadow (di MQL5/Files/). kosong=auto HB_Shadow_<magic>.csv
input string           InpShadowLogFile    = "";
// true=header CSV ditulis ulang tiap restart; false=append
input bool             InpShadowResetCSV   = false;
// P3 v1.27: mirror sinyal shadow ke real broker — instant on/off via panel/GlobalVariable HB_Shadow_<magic>_Mirror
input bool             InpShadowMirror     = false;
// P3 v1.27: nama file state shadow (di MQL5/Files/). kosong=auto HB_Shadow_<magic>.state
input string           InpShadowStateFile  = "";
// P3 v1.27: persist state virtual (P/L, counter, timestamp) ke file + GlobalVariable untuk recovery lintas-restart
input bool             InpShadowPersistState = true;
// P3 v1.27: refresh interval publish GlobalVariable untuk panel indikator baca (tick count)
input int              InpShadowRefreshTick = 10;

input group "===== MULTI-PAIR AGGREGATE RISK (P4) ====="
// 0=disabled. max total lots kaki Main across all instances (self + peer)
input double           InpMaxAggLotsMain   = 0.0;
// 0=disabled. max total notional USD across all instances
input double           InpMaxAggNotionalUSD = 0.0;
// 0=disabled. jika equity drawdown > pct dari peak, blok entry baru selama InpDDBrakeBars
input double           InpDDBrakePct       = 0.0;
// berapa bar blok entry setelah drawdown trigger
input int              InpDDBrakeBars      = 10;
// interval refresh aggregate risk (detik)
input int              InpAggRefreshSec    = 5;
// true=gunakan FILE_COMMON (cross-terminal/broker). false=Files/ terminal lokal saja
input bool             InpAggUseCommonFolder = true;

input group "===== FILTER SINYAL (P5, v1.29) ====="
// 0=off. Pengali cooldown setelah trade rugi (mis. 2.0 → cooldown 2× lama setelah loss)
input double           InpLossCooldownMult  = 0.0;
// 0=off. Blok entry bila spread Main (points) > ini
input int              InpMaxSpreadPts      = 0;
// 0=off. Blok entry bila tick volume Main < ini
input long             InpMinTickVolume     = 0;

//+------------------------------------------------------------------+
//| v1.38: EXTERNAL BRAIN (fase 3a)                                  |
//|   false = identik v1.37 (regresi 0). true = EA jadi eksekutor    |
//|   pasif: entry/exit atas perintah brain via pipe EXT, fail-safe  |
//|   P1/P4/P5 tetap di EA (behavior matrix B0-B3, lihat spek §3).   |
//+------------------------------------------------------------------+
input group "===== EXTERNAL BRAIN (v1.38) ====="
// false = identik v1.37 (regresi 0). true = eksekutor pasif brain
input bool                InpUseExternalBrain     = false;
// "" = pakai InpSyncKey. Pipe EXT = \\.\pipe\MQL5_HB3_<key>_<M|O>_EXT
input string              InpBrainPipeKey         = "";
// File heartbeat (Python tulis, EA baca): "HBHBT|<uptime_ms>|<status>|<model_ver>"
input string              InpBrainHBFile          = "HB_Bridge/hb.txt";
// umur heartbeat maks (detik) sebelum NO-NEW-TRADES (B2)
input int                 InpBrainHBNoTradeSec    = 5;
// umur heartbeat (detik) sebelum EMERGENCY (B3), harus > NoTradeSec
input int                 InpBrainHBEmergencySec  = 30;
// aksi emergency saat brain mati
input ENUM_BRAIN_EMERGENCY InpBrainEmergencyMode  = EMERGENCY_CLOSE_ALL;
// Cross-validate perintah OPEN brain dgn gate EA (master switch)
input bool                InpBrainCrossValidate   = true;
input bool                InpBrainCrossMR         = true;    // gate P2a (MRSeparatorFilterOK)
input bool                InpBrainCrossAgg        = true;    // gate P4 (AggEntryAllowed)
input bool                InpBrainCrossLiquidity  = true;    // gate P5 (LiquidityFilterOK)
input bool                InpBrainCrossPriceMode  = true;    // gate arah (PriceModeAllowsEntry)
// B2 STALE: aktifkan kembali FSM exit lokal (cross-MA + z-stop)
input bool                InpBrainFailoverExits   = true;
// hard cap lot kaki Main perintah brain (0 = off; normalisasi broker tetap jalan)
input double              InpBrainMaxLotMain      = 0.0;
// interval tulis state.csv (detik, >= 1)
input int                 InpBrainStateWriteSec   = 1;
// file state.csv (EA → Python); "" = auto HB_Bridge/state_<M|O>.csv
input string              InpBrainStateFile       = "";
// interval OnTimer pump pipe EXT (ms, >= 50)
input int                 InpBrainPumpMs          = 200;

input group "===== Take Profit ====="
input double           InpTPpoints         = 0;

//input group "===== DATA_PIPE BRIDGE (Tahap 3) ====="
input int              InpBridgePollMs     = 250;
//+------------------------------------------------------------------+
//| GLOBAL STATE                                                     |
//+------------------------------------------------------------------+
CTrade        trade;
CSymbolInfo   symMain, symOverlay;

//+------------------------------------------------------------------+
//| Pilih filling mode berdasarkan SYMBOL_FILLING_MODE broker        |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING GetSupportedFilling(const string sym)
{
   long fillMask = SymbolInfoInteger(sym, SYMBOL_FILLING_MODE);
   if((fillMask & SYMBOL_FILLING_FOK) != 0)   return ORDER_FILLING_FOK;
   if((fillMask & SYMBOL_FILLING_IOC) != 0)   return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
}

//+------------------------------------------------------------------+
//| Kategori retcode sukses server — v1.27: dead code dihapus         |
//| (Inline di PipePoll line 1299 + OnTradeTransaction line 3270)     |
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| Log retcode + deal + volume untuk audit trail                    |
//+------------------------------------------------------------------+
void LogTradeResult(const string tag, bool ok)
{
   uint   rc   = trade.ResultRetcode();
   ulong  deal = trade.ResultDeal();
   double vol  = trade.ResultVolume();
   if(!ok)
      PrintFormat("❌ %s GAGAL | ret=%u %s | deal=%I64u | vol=%.3f",
                  tag, rc, trade.ResultRetcodeDescription(), deal, vol);
   else if(rc == TRADE_RETCODE_DONE_PARTIAL)
      PrintFormat("⚠️ %s PARTIAL FILL | ret=%u %s | deal=%I64u | vol=%.3f",
                  tag, rc, trade.ResultRetcodeDescription(), deal, vol);
   else
      PrintFormat("✅ %s OK | ret=%u | deal=%I64u | vol=%.3f", tag, rc, deal, vol);
}

int               g_indiHandle    = INVALID_HANDLE;
//--- v1.30 Opsi A: true bila handle IND dari iCustom (EA own → release di OnDeinit).
//    false bila dari ChartIndicatorGet (milik chart user → JANGAN di-release).
bool              g_indiOwned     = false;
//--- v1.31: timestamp (ms) retry terakhir OnTick → cari visual IND & switch dari
//    fallback iCustom. Throttle 60s supaya tidak boros CPU tiap tick.
ulong             g_lastIndRetryMs = 0;
string            g_mainSym       = "";
string            g_overlaySym    = "";
int               g_mainDigits    = 0;
int               g_overlayDigits = 0;
ENUM_TIMEFRAMES   g_chartTF       = PERIOD_CURRENT;

double g_tickValueMain = 0.0, g_tickSizeMain = 1.0;
double g_tickValueOver = 0.0, g_tickSizeOver = 1.0;
double g_contractSizeMain = 1.0, g_contractSizeOver = 1.0;
double g_hedgeRatio = 1.0;
double g_olsBeta = 1.0;       // P2b: β price-level OLS (Overlay / Main)
bool   g_olsValid = false;    // P2b: β valid (dalam range + sample cukup)?

//--- P3: Shadow Execution state
string g_shadowFile   = "";
bool   g_shadowHeaderWritten = false;
ulong  g_shadowTradeId = 0;
//--- P3 v1.27: Shadow Mirror + state persistence
bool     g_shadowMirror          = false;
string   g_shadowStateFile        = "";
double   g_shadowPnL              = 0.0;   // cumulative realized virtual P/L (account currency)
int      g_shadowTradeWins        = 0;
int      g_shadowTradeLosses      = 0;
double   g_shadowGrossProfit      = 0.0;
double   g_shadowGrossLoss        = 0.0;
datetime g_shadowLastEntryTime    = 0;
datetime g_shadowLastExitTime     = 0;
double   g_shadowEntryPriceMain   = 0.0;  // entry price Main saat OPEN (untuk P/L calc)
int      g_shadowEntrySide        = 0;    // 0=none, 1=sell, 2=buy
double   g_shadowEntryLotMain     = 0.0;
int      g_shadowRefreshCounter   = 0;

//--- P4: Multi-Pair aggregate risk state
double g_equityPeak       = 0.0;
int    g_ddBrakeLeft       = 0;
datetime g_ddBrakeSetBar   = 0;
double g_aggLotsMainSelf   = 0.0;
double g_aggNotionalSelf   = 0.0;
double g_aggLotsMainAll    = 0.0;
double g_aggNotionalAll   = 0.0;
int    g_aggInstanceCount  = 1;
ulong  g_lastAggRefreshMs  = 0;
string g_aggSelfFile       = "";

//--- P5 v1.29: filter sinyal state
bool     g_lastTradeWasLoss  = false;   // set di close (shadow pl<0 / live POSITION_PROFIT<0)
ulong    g_lastLiquidityLogMs = 0;      // throttle log liquidity filter

double g_basisT = EMPTY_VALUE, g_basisPrev = EMPTY_VALUE;
double g_maT    = EMPTY_VALUE, g_maPrev    = EMPTY_VALUE;
double g_upT    = EMPTY_VALUE, g_upPrev    = EMPTY_VALUE;
double g_loT    = EMPTY_VALUE, g_loPrev    = EMPTY_VALUE;

bool     g_armedSell  = false;
bool     g_armedBuy   = false;
bool     g_inSellPos  = false;
bool     g_inBuyPos   = false;
int      g_cooldownLeft = 0;
datetime g_cooldownSetBar = 0;
datetime g_lastProcessedBar = 0;
int      g_cooldownBars = 0;

int      g_armedSellBarsAgo  = 0;
int      g_armedBuyBarsAgo   = 0;
bool     g_armedSellExpired  = false;
bool     g_armedBuyExpired   = false;
int      g_barsElapsed       = 0;
int      g_effConfirmationBars = 1;

long     g_magic = 0;

bool     g_isMaster       = true;
string   g_bridgeKey      = "";
string   g_srvPipeName    = "";
string   g_cliPipeName    = "";
long     g_srvHandle      = INVALID_HANDLE_VALUE;
bool     g_srvConnected   = false;
long     g_cliHandle      = INVALID_HANDLE_VALUE;
ulong    g_lastSrvCreateMs  = 0;
int      g_srvRetryCount    = 0;   // v1.36: retry counter untuk SRV_MAX_RETRIES
ulong    g_lastCliAttemptMs = 0;

ulong    g_cmdSeq         = 0;
ulong    g_slaveLastSeq   = 0;
ulong    g_masterSessionId = 0;
ulong    g_slaveSeenSession = 0;
int      g_slaveState     = HB3_STATE_FLAT;

double   g_slaveTickValue    = 0.0;
double   g_slaveTickSize     = 1.0;
double   g_slaveContractSize = 1.0;
bool     g_slaveInPos   = false;
bool     g_slaveIsSell  = false;

ulong    g_ackSeq = 0;
uint     g_ackRet = 0;
bool     g_ackRecv = false;

ulong    g_txSeq            = 0;
ulong    g_ackTxId          = 0;
ulong    g_lastSlaveSpecMs  = 0;
bool     g_pendingSlaveClose = false;
ulong    g_lastRepairMs     = 0;

#define HB_STATE_VERSION  1
#define HB_SHADOW_STATE_VERSION  2
string   g_stateFile = "";

struct HbMetrics {
   ulong orphanDet;
   ulong orphanFix;
   ulong pipeRecon;
   ulong ackTo;
   int   stateLoad;
   ulong stateLoadTs;
   ulong orphanDetMs;
   ulong lastRecoverLatencyMs;
};
HbMetrics g_metrics;

uchar    g_rxBuffer[];
int      g_rxSize = 0;

double   g_dynTickValueMain = 0.0, g_dynTickSizeMain = 1.0;
double   g_dynTickValueOver = 0.0, g_dynTickSizeOver = 1.0;

//--- v1.38: EXTERNAL BRAIN state
bool            g_extActive         = false;   // cache InpUseExternalBrain (validated)
int             g_extPumpMs         = 200;     // clamp InpBrainPumpMs
string          g_extPipeName       = "";
long            g_extSrvHandle      = INVALID_HANDLE_VALUE;
bool            g_extConnected      = false;
int             g_extRetryCount     = 0;
ulong           g_lastExtCreateMs   = 0;
uchar           g_extRxBuffer[];
int             g_extRxSize         = 0;
ulong           g_extLastSeq        = 0;       // SEQ brain terakhir dieksekusi (idempotensi)
ulong           g_extBrainSession   = 0;       // SESSION brain (deteksi restart)
bool            g_extNeedPing       = true;    // wajib PING sebelum OPEN pertama / setelah restart
ENUM_BRAIN_MODE g_brainMode         = BM_OFF;
bool            g_hbCacheValid      = false;   // hasil ExtReadHeartbeat terakhir
ulong           g_hbLastUptimeMs    = 0;
int             g_hbStatus          = 0;
int             g_hbModelVer        = 0;
bool            g_hbEverFresh       = false;   // pernah FRESH → file hilang = EMERGENCY
ulong           g_extFreshStreakMs  = 0;       // streak HB fresh utk pemulihan mode
ulong           g_lastHBReadMs      = 0;       // throttle baca hb.txt (1 dtk)
ulong           g_extLastCheckMs    = 0;
ulong           g_lastBrainWarnMs   = 0;       // throttle log B2
ulong           g_lastEmergencyRetryMs = 0;
string          g_extStateFile      = "";
ulong           g_extLastStateWriteMs = 0;
ulong           g_extLastAckSeq     = 0;       // last_ack_seq utk state.csv
int             g_extLastReason     = 0;       // REASON ACK terakhir (diagnostik)
double          g_zscoreLast        = 0.0;     // diagnostik state.csv

//+------------------------------------------------------------------+
//| ASYNC PIPE STATE MACHINE (v1.25 / P0b)                           |
//|   Menggantikan PipeSendCommandAndWaitAck (blocking while+Sleep).|
//|   PipeSendCommand() kirim packet + set g_pipe.phase → return.    |
//|   PipePoll() di OnTick cek ack/timeout, rollback/transition.     |
//|   Pipe tidak membekukan OnTick → indikator & panel EA tetap UP.  |
//+------------------------------------------------------------------+
enum ENUM_PIPE_PHASE {
   PP_IDLE = 0,
   PP_OPEN_SENT,          // OPEN packet terkirim, menunggu ack
   PP_OPEN_CANCEL_SENT,   // OPEN gagal → CLOSE cancel terkirim, menunggu ack
   PP_CLOSE_SENT          // CLOSE packet terkirim (exit normal / repair)
};

enum ENUM_PIPE_RESULT { PR_NONE, PR_OPEN_OK, PR_OPEN_FAIL, PR_CLOSE_OK, PR_CLOSE_FAIL };

struct PendingPipe {
   ENUM_PIPE_PHASE  phase;
   ushort           cmd;            // HB3_CMD_OPEN / HB3_CMD_CLOSE
   ulong            seq;
   ulong            txId;
   bool             isSellSide;
   double           lot;
   double           tpPoints;
   ulong            startMs;
   ulong            timeoutMs;
   bool             isAveraging;    // OPEN: averaging (kaki-1 sudah di pos) atau fresh
   bool             isRepairClose;  // CLOSE: mode repair (reset g_pendingSlaveClose kalau slave FLAT)
};
PendingPipe g_pipe = { PP_IDLE, 0, 0, 0, false, 0.0, 0.0, 0, 0, false, false };

ENUM_PIPE_RESULT g_pipeResult          = PR_NONE;
bool             g_pipeResultIsSell    = false;
bool             g_pipeResultIsAveraging = false;

//+------------------------------------------------------------------+
//| DJB2 String Hash (64-bit) + avalanche finalizer                  |
//+------------------------------------------------------------------+
ulong HashStringDJB2(const string s)
{
   ulong hash = 5381;
   int len = StringLen(s);
   for(int i = 0; i < len; i++)
      hash = ((hash << 5) + hash) + (ushort)StringGetCharacter(s, i);
   const ulong MURMUR_C1 = ((ulong)0xFF51AFD7 << 32) | (ulong)0xED558CCD;
   hash ^= hash >> 33;
   hash *= MURMUR_C1;
   hash ^= hash >> 33;
   return hash;
}

//--- Wire packet offsets
#define HB3_OFF_MAGIC     0
#define HB3_OFF_VERSION   4
#define HB3_OFF_CMD       6
#define HB3_OFF_SEQ       8
#define HB3_OFF_ISSELL    12
#define HB3_OFF_LOT       16
#define HB3_OFF_TPPOINTS  24
#define HB3_OFF_RETCODE   32
#define HB3_OFF_STATE     36
#define HB3_OFF_TICKVAL   40
#define HB3_OFF_TICKSIZE  48
#define HB3_OFF_CONTSIZE  56
#define HB3_OFF_SENTMS    64
#define HB3_OFF_SESSION   72
#define HB3_OFF_TXID      80

union DoubleUlong { double d; ulong u; };

//+------------------------------------------------------------------+
//| Framing helpers                                                  |
//+------------------------------------------------------------------+
void PutUShort(uchar &buf[], int off, ushort v)
{
   buf[off]   = (uchar)(v & 0xFF);
   buf[off+1] = (uchar)((v >> 8) & 0xFF);
}
ushort GetUShort(const uchar &buf[], int off)
{
   return (ushort)(((uint)buf[off]) | ((uint)buf[off+1] << 8));
}
void PutUInt(uchar &buf[], int off, uint v)
{
   buf[off]   = (uchar)(v & 0xFF);
   buf[off+1] = (uchar)((v >> 8)  & 0xFF);
   buf[off+2] = (uchar)((v >> 16) & 0xFF);
   buf[off+3] = (uchar)((v >> 24) & 0xFF);
}
uint GetUInt(const uchar &buf[], int off)
{
   return ((uint)buf[off]) | ((uint)buf[off+1] << 8) |
          ((uint)buf[off+2] << 16) | ((uint)buf[off+3] << 24);
}
void PutULong(uchar &buf[], int off, ulong v)
{
   buf[off]   = (uchar)(v & 0xFF);
   buf[off+1] = (uchar)((v >> 8)  & 0xFF);
   buf[off+2] = (uchar)((v >> 16) & 0xFF);
   buf[off+3] = (uchar)((v >> 24) & 0xFF);
   buf[off+4] = (uchar)((v >> 32) & 0xFF);
   buf[off+5] = (uchar)((v >> 40) & 0xFF);
   buf[off+6] = (uchar)((v >> 48) & 0xFF);
   buf[off+7] = (uchar)((v >> 56) & 0xFF);
}
ulong GetULong(const uchar &buf[], int off)
{
   return ((ulong)buf[off])       | ((ulong)buf[off+1] << 8)  |
          ((ulong)buf[off+2] << 16) | ((ulong)buf[off+3] << 24) |
          ((ulong)buf[off+4] << 32) | ((ulong)buf[off+5] << 40) |
          ((ulong)buf[off+6] << 48) | ((ulong)buf[off+7] << 56);
}
void PutDouble(uchar &buf[], int off, double v)
{
   DoubleUlong du; du.d = v;
   PutULong(buf, off, du.u);
}
double GetDouble(const uchar &buf[], int off)
{
   DoubleUlong du; du.u = GetULong(buf, off);
   return du.d;
}

//+------------------------------------------------------------------+
//| Dynamic Hedge Ratio — recompute tiap bar dari specs live         |
//+------------------------------------------------------------------+
void UpdateDynamicHedgeRatio()
{
   if(InpHedgeMode != HEDGE_DYNAMIC) return;
   if(InpDataSource == DATA_LOCAL)
   {
      g_dynTickValueMain = SymbolInfoDouble(g_mainSym,    SYMBOL_TRADE_TICK_VALUE);
      g_dynTickSizeMain  = SymbolInfoDouble(g_mainSym,    SYMBOL_TRADE_TICK_SIZE);
      g_dynTickValueOver = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_VALUE);
      g_dynTickSizeOver  = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_SIZE);
   }
   else
   {
      g_dynTickValueMain = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_VALUE);
      g_dynTickSizeMain  = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_SIZE);
      g_dynTickValueOver = g_slaveTickValue;
      g_dynTickSizeOver  = g_slaveTickSize;
   }
   if(g_dynTickSizeMain <= 0) g_dynTickSizeMain = 1.0;
   if(g_dynTickSizeOver <= 0) g_dynTickSizeOver = 1.0;
   double vpuMain = g_dynTickValueMain / g_dynTickSizeMain;
   double vpuOver = g_dynTickValueOver / g_dynTickSizeOver;
   if(vpuOver <= 0.0) return;
   double newRatio = vpuMain / vpuOver;
   if(MathAbs(newRatio - g_hedgeRatio) > 0.001)
   {
      PrintFormat("🔄 Hedge ratio dynamic: %.4f → %.4f", g_hedgeRatio, newRatio);
      g_hedgeRatio = newRatio;
   }
}

//+------------------------------------------------------------------+
//| Recompute hedge ratio untuk HEDGE_CONTRACT_VALUE                 |
//+------------------------------------------------------------------+
void UpdateContractValueHedgeRatio()
{
   if(InpHedgeMode != HEDGE_CONTRACT_VALUE) return;
   if(!(InpDataSource == DATA_PIPE && g_isMaster)) return;
   if(g_slaveTickValue <= 0.0) return;
   double vpuMain = g_tickValueMain / g_tickSizeMain;
   double vpuOver = g_slaveTickValue / g_slaveTickSize;
   if(vpuOver <= 0.0) return;
   double newRatio = vpuMain / vpuOver;
   if(MathAbs(newRatio - g_hedgeRatio) > 0.001)
   {
      PrintFormat("🔄 Hedge ratio contract-value: %.4f → %.4f", g_hedgeRatio, newRatio);
      g_hedgeRatio = newRatio;
   }
}

//+------------------------------------------------------------------+
//| OLS HEDGE (P2b) — β price-level dari regresi Overlay = α + β·Main |
//|   β = Cov(Main, Overlay) / Var(Main). Satuan: [Overlay / Main].  |
//|   Hedge dolar: lotO × csO × β = lotM × csM                      |
//|                → lotO = lotM × (csM / csO) × (1 / β)             |
//|   g_hedgeRatio menyimpan bentuk final yang SIAP dipakai:         |
//|     ratio = (csM/csO) / β   (untuk HEDGE_OLS_PRICE).             |
//+------------------------------------------------------------------+
double CalcOLS_Beta(int lookback)
{
   if(lookback < 10) return 1.0;
   double mainClose[], overClose[];
   ArraySetAsSeries(mainClose, true);
   ArraySetAsSeries(overClose, true);
   int cm = CopyClose(g_mainSym,    g_chartTF, 1, lookback, mainClose);
   int co = CopyClose(g_overlaySym, g_chartTF, 1, lookback, overClose);
   if(cm < lookback || co < lookback) return 1.0;
   double meanM = 0.0, meanO = 0.0;
   for(int i = 0; i < lookback; i++) { meanM += mainClose[i]; meanO += overClose[i]; }
   meanM /= (double)lookback;
   meanO /= (double)lookback;
   double cov = 0.0, varM = 0.0;
   for(int i = 0; i < lookback; i++)
   {
      cov  += (mainClose[i] - meanM) * (overClose[i] - meanO);
      varM += (mainClose[i] - meanM) * (mainClose[i] - meanM);
   }
   if(varM <= 0.0) return 1.0;
   return cov / varM;
}

//+------------------------------------------------------------------+
//| Update hedge ratio untuk HEDGE_OLS_PRICE                         |
//|   DATA_LOCAL: hitung β langsung dari CopyClose.                  |
//|   DATA_PIPE master: Overlay tidak punya history lokal →          |
//|     fallback ke CONTRACT_VALUE (roadmap P3: perluasan protokol). |
//+------------------------------------------------------------------+
void UpdateOLSHedgeRatio()
{
   if(InpHedgeMode != HEDGE_OLS_PRICE) return;
   if(InpDataSource == DATA_PIPE)
   {
      //--- PIPE master: tidak punya history Overlay. Fallback kontrak-value.
      static ulong lastWarnMs = 0;
      ulong nowMs = GetTickCount64();
      if(nowMs - lastWarnMs > 60000)
      {
         PrintFormat("⚠️ OLS_PRICE pada DATA_PIPE: fallback ke CONTRACT_VALUE (Overlay history unavailable). "
                     "Roadmap P3: perluasan protokol pipe untuk history Overlay.");
         lastWarnMs = nowMs;
      }
      g_olsValid = false;
      if(g_slaveTickValue > 0.0)
      {
         double vpuMain = g_tickValueMain / g_tickSizeMain;
         double vpuOver = g_slaveTickValue / g_slaveTickSize;
         if(vpuOver > 0.0)
         {
            double newRatio = vpuMain / vpuOver;
            if(MathAbs(newRatio - g_hedgeRatio) > 0.001)
            {
               PrintFormat("🔄 Hedge ratio (OLS→CV fallback): %.4f → %.4f",
                           g_hedgeRatio, newRatio);
               g_hedgeRatio = newRatio;
            }
         }
      }
      return;
   }
   //--- DATA_LOCAL: hitung β langsung
   double beta = CalcOLS_Beta(InpOLSLookback);
   g_olsBeta   = beta;
   g_olsValid  = (beta >= InpOLSMin && beta <= InpOLSMax && g_barsElapsed >= InpOLSMinBars);
   if(!g_olsValid)
   {
      static ulong lastRangeWarnMs = 0;
      ulong nowMs = GetTickCount64();
      if(nowMs - lastRangeWarnMs > 30000)
      {
         PrintFormat("⚠️ OLS β=%.4f di luar range [%.2f, %.2f] atau sample < %d → fallback CONTRACT_VALUE",
                     beta, InpOLSMin, InpOLSMax, InpOLSMinBars);
         lastRangeWarnMs = nowMs;
      }
      double vpuMain = g_tickValueMain / g_tickSizeMain;
      double vpuOver = g_tickValueOver / g_tickSizeOver;
      if(vpuOver <= 0.0) return;
      double newRatio = vpuMain / vpuOver;
      if(MathAbs(newRatio - g_hedgeRatio) > 0.001)
         g_hedgeRatio = newRatio;
      return;
   }
   //--- β valid → lotO = lotM × (csM/csO) × (1/β)
   double ratio = (g_contractSizeMain / g_contractSizeOver) / beta;
   if(MathAbs(ratio - g_hedgeRatio) > 0.001)
   {
      PrintFormat("🔄 Hedge ratio OLS: %.4f → %.4f (β=%.4f, csM=%.2f, csO=%.2f)",
                  g_hedgeRatio, ratio, beta, g_contractSizeMain, g_contractSizeOver);
      g_hedgeRatio = ratio;
   }
}

//+------------------------------------------------------------------+
//| MULTI-PAIR AGGREGATE RISK (P4)                                   |
//|   Skema: tiap instance HybridBasis_EA menulis file heartbeat ke  |
//|   MQL5/Files/[Common/]HB_Agg_<magic>.agg yang berisi 1 baris:    |
//|   magic|symbol_main|symbol_over|lots_main|notional_usd|equity|   |
//|   timestamp_ms                                                  |
//|   Tiap refresh (InpAggRefreshSec), instance:                    |
//|     1. tulis snapshot sendiri                                   |
//|     2. scan semua file HB_Agg_*.agg → aggregate lots + notional  |
//|     3. update g_aggLotsMainAll, g_aggNotionalAll, g_aggInstanceCount |
//|   Drawdown brake: pantau equity, bila drop dari peak > pct,    |
//|   blok entry baru selama InpDDBrakeBars.                       |
//+------------------------------------------------------------------+

// Hitung total lots + notional USD posisi magic di instance ini
void CalcSelfExposure(double &outLotsMain, double &outNotionalUSD)
{
   outLotsMain = 0.0;
   outNotionalUSD = 0.0;
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      double vol = PositionGetDouble(POSITION_VOLUME);
      long typ = PositionGetInteger(POSITION_TYPE);
      if(sym == g_mainSym)
         outLotsMain += (typ == POSITION_TYPE_BUY) ? vol : -vol;
      //--- notional USD = volume × contract size × price (approx)
      double cs   = SymbolInfoDouble(sym, SYMBOL_TRADE_CONTRACT_SIZE);
      double price = SymbolInfoDouble(sym, SYMBOL_BID);
      outNotionalUSD += vol * cs * price;
   }
   outLotsMain = MathAbs(outLotsMain);
   //--- P4 v1.28: pure-shadow (mirror OFF) → posisi virtual dihitung sebagai
   //    exposure simulated. Aggregate gate & heartbeat jadi merefleksikan
   //    perilaku live yang disimulasikan (shadow = simulator setia, termasuk cap).
   if(InpShadowMode && !g_shadowMirror && g_shadowEntrySide != 0 &&
      g_shadowEntryLotMain > 0.0)
   {
      if(g_shadowEntryLotMain > outLotsMain) outLotsMain = g_shadowEntryLotMain;
      double csS = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_CONTRACT_SIZE);
      double prS = SymbolInfoDouble(g_mainSym, SYMBOL_BID);
      outNotionalUSD += g_shadowEntryLotMain * ((csS > 0.0) ? csS : 1.0) * ((prS > 0.0) ? prS : 0.0);
   }
}

// Tulis heartbeat self ke file agg
void AggWriteSelfHeartbeat()
{
   if(g_aggSelfFile == "") return;
   int flags = FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_SHARE_READ;
   if(InpAggUseCommonFolder) flags |= FILE_COMMON;
   int h = FileOpen(g_aggSelfFile, flags);
   if(h == INVALID_HANDLE) return;
   double lotsM, notional;
   CalcSelfExposure(lotsM, notional);
   g_aggLotsMainSelf = lotsM;
   g_aggNotionalSelf = notional;
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   ulong ts = GetTickCount64();
   FileWriteString(h, StringFormat(
      "HBAGG|%I64d|%s|%s|%.4f|%.2f|%.2f|%I64u\n",
      g_magic, g_mainSym, g_overlaySym, lotsM, notional, equity, ts));
   FileClose(h);
}

// Baca 1 file heartbeat peer, return false bila file invalid/stale
bool AggReadHeartbeat(const string fname, ulong nowMs,
                      double &lotsM, double &notional, ulong &ts)
{
   int flags = FILE_READ | FILE_TXT | FILE_ANSI | FILE_SHARE_READ;
   if(InpAggUseCommonFolder) flags |= FILE_COMMON;
   int h = FileOpen(fname, flags);
   if(h == INVALID_HANDLE) return false;
   string content = "";
   while(!FileIsEnding(h))
      content += FileReadString(h) + "\n";
   FileClose(h);
   string lines[];
   int n = StringSplit(content, '\n', lines);
   if(n < 1) return false;
   for(int i = 0; i < n; i++)
   {
      string parts[];
      int pn = StringSplit(lines[i], '|', parts);
      if(pn < 8) continue;
      if(parts[0] != "HBAGG") continue;
      lotsM   = (double)StringToDouble(parts[4]);
      notional= (double)StringToDouble(parts[5]);
      ts      = (ulong)StringToInteger(parts[7]);
      //--- stale check: lewat 3× refresh interval dianggap mati
      ulong maxAge = (ulong)MathMax(15, InpAggRefreshSec * 3) * 1000;
      if((nowMs - ts) > maxAge) return false;
      return true;
   }
   return false;
}

// Refresh aggregate: tulis self, scan peer, hitung total
void AggRefresh()
{
   if(InpMaxAggLotsMain <= 0.0 && InpMaxAggNotionalUSD <= 0.0 && InpDDBrakePct <= 0.0)
      return;
   ulong nowMs = GetTickCount64();
   //--- P3 v1.27 fix: clamp InpAggRefreshSec >= 1 (anti refresh tiap tick bila 0)
   int aggRefresh = MathMax(1, InpAggRefreshSec);
   if(g_lastAggRefreshMs != 0 && (nowMs - g_lastAggRefreshMs) < (ulong)(aggRefresh * 1000))
      return;
   g_lastAggRefreshMs = nowMs;
   AggWriteSelfHeartbeat();
   //--- scan peer files (v1.28: bila FileFindFirst gagal, tetap pakai self-only)
   string mask = "HB_Agg_*.agg";
   string fn;
   double totalLots = 0.0, totalNotional = 0.0;
   int instCount = 0;
   ulong hfind = FileFindFirst(mask, fn, InpAggUseCommonFolder);
   if(hfind != INVALID_HANDLE)
   {
      do
      {
         if(fn == g_aggSelfFile) { instCount++; continue; }  // self dihitung via heartbeat self
         double lotsM, notional; ulong ts;
         if(AggReadHeartbeat(fn, nowMs, lotsM, notional, ts))
         {
            totalLots    += lotsM;
            totalNotional += notional;
            instCount++;
         }
      }
      while(FileFindNext(hfind, fn));
      FileFindClose(hfind);
   }
   //--- tambah self (ambil dari heartbeat self)
   totalLots    += g_aggLotsMainSelf;
   totalNotional += g_aggNotionalSelf;
   g_aggLotsMainAll   = totalLots;
   g_aggNotionalAll   = totalNotional;
   g_aggInstanceCount = MathMax(1, instCount);
}

//--- Drawdown brake update (dipanggil tiap OnTick)
void AggUpdateDDBrake()
{
   if(InpDDBrakePct <= 0.0) return;
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq > g_equityPeak) g_equityPeak = eq;
   double ddPct = (g_equityPeak > 0.0) ? (g_equityPeak - eq) / g_equityPeak * 100.0 : 0.0;
   if(ddPct > InpDDBrakePct && g_ddBrakeLeft <= 0)
   {
      g_ddBrakeLeft  = InpDDBrakeBars;
      g_ddBrakeSetBar= g_lastProcessedBar;
      PrintFormat("🛑 DD-BRAKE aktif | dd=%.2f%% > %.2f%% | blok %d bar",
                  ddPct, InpDDBrakePct, InpDDBrakeBars);
   }
   if(g_ddBrakeLeft > 0 && g_lastProcessedBar != g_ddBrakeSetBar)
      g_ddBrakeLeft--;
}

//--- Gate: boleh entry baru? (P4, v1.28: proyeksi lots+notional posisi baru)
bool AggEntryAllowed(double addLotsMain)
{
   if(g_ddBrakeLeft > 0) return false;
   static ulong lastLogMs = 0;
   ulong nowMs = GetTickCount64();
   bool logNow = (nowMs - lastLogMs > 30000);
   if(InpMaxAggLotsMain > 0.0)
   {
      double projLots = g_aggLotsMainAll + addLotsMain;
      if(projLots > InpMaxAggLotsMain)
      {
         if(logNow)
         {
            PrintFormat("🛑 AGG lot gate: %.4f + %.2f = %.4f > %.2f",
                        g_aggLotsMainAll, addLotsMain, projLots, InpMaxAggLotsMain);
            lastLogMs = nowMs;
         }
         return false;
      }
   }
   if(InpMaxAggNotionalUSD > 0.0)
   {
      //--- proyeksi notional posisi baru (formula sama dgn CalcSelfExposure)
      double cs    = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_CONTRACT_SIZE);
      double price = SymbolInfoDouble(g_mainSym, SYMBOL_BID);
      double addNotional = addLotsMain * ((cs > 0.0) ? cs : 1.0) * ((price > 0.0) ? price : 0.0);
      double projNot = g_aggNotionalAll + addNotional;
      if(projNot > InpMaxAggNotionalUSD)
      {
         if(logNow)
         {
            PrintFormat("🛑 AGG notional gate: %.2f + %.2f = %.2f > %.2f",
                        g_aggNotionalAll, addNotional, projNot, InpMaxAggNotionalUSD);
            lastLogMs = nowMs;
         }
         return false;
      }
   }
   return true;
}

//+------------------------------------------------------------------+
//| P5 v1.29: Cooldown efektif (loss-aware). Bila trade terakhir rugi|
//|   dan InpLossCooldownMult > 0, cooldown = base × multiplier.     |
//+------------------------------------------------------------------+
int EffectiveCooldown()
{
   if(InpLossCooldownMult > 0.0 && g_lastTradeWasLoss)
      return (int)MathMax(g_cooldownBars, (int)(g_cooldownBars * InpLossCooldownMult + 0.5));
   return g_cooldownBars;
}

//+------------------------------------------------------------------+
//| P5 v1.29: Liquidity filter — spread & tick volume gate.         |
//|   Return true bila lolos (atau disabled). Throttled log saat block.|
//+------------------------------------------------------------------+
bool LiquidityFilterOK()
{
   if(InpMaxSpreadPts <= 0 && InpMinTickVolume <= 0) return true;
   long spread = SymbolInfoInteger(g_mainSym, SYMBOL_SPREAD);
   //--- v1.29 fix: SYMBOL_VOLUME_REAL ada di ENUM_SYMBOL_INFO_DOUBLE (bukan
   //    INTEGER) — compile error. Gunakan iVolume() (tick volume bar) yang
   //    tersedia universal, termasuk forex. Ambil bar terakhir selesai (shift=1)
   //    sebagai proxy likuiditas — nilai stabil, tidak tumbuh seperti shift=0.
   long tickVol = iVolume(g_mainSym, PERIOD_CURRENT, 1);
   bool blocked = false;
   string reason = "";
   if(InpMaxSpreadPts > 0 && spread > InpMaxSpreadPts)
   {
      blocked = true;
      reason = StringFormat("spread=%d > %d", (int)spread, InpMaxSpreadPts);
   }
   if(InpMinTickVolume > 0 && tickVol < InpMinTickVolume)
   {
      blocked = true;
      string volMsg = StringFormat("vol=%I64d < %I64d", tickVol, InpMinTickVolume);
      reason = (reason != "") ? (reason + " | " + volMsg) : volMsg;
   }
   if(blocked)
   {
      ulong nowMs = GetTickCount64();
      if(nowMs - g_lastLiquidityLogMs > 30000)
      {
         PrintFormat("🛑 LIQUIDITY gate: %s | sym=%s", reason, g_mainSym);
         g_lastLiquidityLogMs = nowMs;
      }
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| P5 v1.29: Capture P/L posisi live sebelum close (untuk loss-aware|
//|   cooldown di mode live/non-shadow). Set g_lastTradeWasLoss.     |
//+------------------------------------------------------------------+
void CaptureClosedPnL()
{
   double totalProfit = 0.0;
   bool found = false;
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      if(sym != g_mainSym && sym != g_overlaySym) continue;
      totalProfit += PositionGetDouble(POSITION_PROFIT)
                   + PositionGetDouble(POSITION_SWAP);
      found = true;
   }
   if(found) g_lastTradeWasLoss = (totalProfit < 0.0);
}

//+------------------------------------------------------------------+
//| P5 v1.29: Unrealized virtual P/L dari posisi shadow terbuka.     |
//|   Return 0 bila flat. Formula identik dgn ShadowCloseBasisPosition.|
//+------------------------------------------------------------------+
double CalcShadowOpenPL()
{
   if(g_shadowEntrySide == 0 || g_shadowEntryPriceMain <= 0.0 || g_shadowEntryLotMain <= 0.0)
      return 0.0;
   double pt = SymbolInfoDouble(g_mainSym, SYMBOL_POINT);
   double tv = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_SIZE);
   if(pt <= 0.0 || tv <= 0.0 || ts <= 0.0) return 0.0;
   symMain.RefreshRates();
   double curPrice = (g_shadowEntrySide == 1) ? symMain.Ask() : symMain.Bid();
   double priceDiff = (g_shadowEntrySide == 1)
                    ? (g_shadowEntryPriceMain - curPrice)
                    : (curPrice - g_shadowEntryPriceMain);
   return priceDiff / pt * (tv / ts) * g_shadowEntryLotMain;
}

//+------------------------------------------------------------------+
//| Win32 error helper                                               |
//+------------------------------------------------------------------+
string Win32ErrorText(int code)
{
   switch(code)
   {
      case 0:   return "SUCCESS";
      case 2:   return "FILE_NOT_FOUND";
      case 5:   return "ACCESS_DENIED";
      case 87:  return "INVALID_PARAMETER";
      case 109: return "BROKEN_PIPE";
      case 183: return "ALREADY_EXISTS";
      case 231: return "PIPE_BUSY";
      case 232: return "PIPE_CLOSING";
      case 535: return "PIPE_CONNECTED";
      case 536: return "PIPE_LISTENING";
   }
   return StringFormat("WIN32_ERR_%d", code);
}

//+------------------------------------------------------------------+
//| Build packet — isi buffer 104 byte                               |
//+------------------------------------------------------------------+
void BuildPacket(uchar &buf[], ushort cmd, ulong seq, uint isSell,
                 double lot, double tpPoints, uint retcode, uint state,
                 double tickVal, double tickSize, double contSize, ulong txId)
{
   ArrayResize(buf, HB3_PACKET_BYTES);
   ArrayInitialize(buf, 0);
   PutUInt(buf,   HB3_OFF_MAGIC,    HB3_PIPE_MAGIC);
   PutUShort(buf, HB3_OFF_VERSION,  HB3_PIPE_VERSION);
   PutUShort(buf, HB3_OFF_CMD,      cmd);
   PutUInt(buf,   HB3_OFF_SEQ,      (uint)seq);
   PutUInt(buf,   HB3_OFF_ISSELL,   isSell);
   PutDouble(buf, HB3_OFF_LOT,      lot);
   PutDouble(buf, HB3_OFF_TPPOINTS, tpPoints);
   PutUInt(buf,   HB3_OFF_RETCODE,  retcode);
   PutUInt(buf,   HB3_OFF_STATE,    state);
   PutDouble(buf, HB3_OFF_TICKVAL,  tickVal);
   PutDouble(buf, HB3_OFF_TICKSIZE, tickSize);
   PutDouble(buf, HB3_OFF_CONTSIZE, contSize);
   PutULong(buf,  HB3_OFF_SENTMS,   (ulong)GetTickCount64());
   PutULong(buf,  HB3_OFF_SESSION,
            g_isMaster ? g_masterSessionId : g_slaveSeenSession);
   PutULong(buf,  HB3_OFF_TXID, txId);
}

//+------------------------------------------------------------------+
//| Pipe server housekeeping                                         |
//+------------------------------------------------------------------+
void CloseServerPipe()
{
   if(g_srvHandle != INVALID_HANDLE_VALUE)
   {
      CloseHandle(g_srvHandle);
      g_srvHandle = INVALID_HANDLE_VALUE;
   }
   g_srvConnected = false;
}
void CloseClientHandle()
{
   if(g_cliHandle != INVALID_HANDLE_VALUE)
   {
      CloseHandle(g_cliHandle);
      g_cliHandle = INVALID_HANDLE_VALUE;
   }
}
bool CreateServerPipeCore(bool verbose)
{
   CloseServerPipe();
   g_srvHandle = CreateNamedPipeW(g_srvPipeName, PIPE_ACCESS_DUPLEX,
                                  PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_NOWAIT,
                                  1, 65536, 65536, 0, 0);
   if(g_srvHandle == INVALID_HANDLE_VALUE)
   {
      if(verbose)
      {
         int err = RtlGetLastWin32Error();
         PrintFormat("PIPE TX: CreateNamedPipeW GAGAL | %s | Win32Err=%d (%s)",
                     g_srvPipeName, err, Win32ErrorText(err));
      }
      return false;
   }
   return true;
}
void HousekeepingServer()
{
   if(g_srvHandle == INVALID_HANDLE_VALUE)
   {
      //--- v1.36: batasi total retry (SRV_MAX_RETRIES) untuk hindari loop tanpa henti.
      //    Tanpa limit, bila pipe selalu gagal dibuat (misal peer offline total),
      //    retry tiap 500ms terus menerus tanpa pernah berhenti → CPU & log spam.
      if(g_srvRetryCount >= SRV_MAX_RETRIES)
      {
         static ulong lastSrvFailMs = 0;
         ulong nowMs = GetTickCount64();
         if(nowMs - lastSrvFailMs >= 30000)
         {
            PrintFormat("❌ PIPE TX: pipe server GAGAL setelah %d retry (%d ms), berhenti retry. "
                        "Periksa peer & network. Pipe=%s",
                        SRV_MAX_RETRIES, SRV_MAX_RETRIES * SRV_RECREATE_MS, g_srvPipeName);
            lastSrvFailMs = nowMs;
         }
         return;
      }

      ulong nowMs = GetTickCount64();
      if(g_lastSrvCreateMs == 0 || (nowMs - g_lastSrvCreateMs) >= SRV_RECREATE_MS)
      {
         g_lastSrvCreateMs = nowMs;
         g_srvRetryCount++;
         if(!CreateServerPipeCore(false))
         {
            static ulong lastSrvErrWarnMs = 0;
            if(nowMs - lastSrvErrWarnMs >= 10000)
            {
               int err = RtlGetLastWin32Error();
               PrintFormat("PIPE TX: pipe server belum bisa dibuat (%d/%d) | %s | Win32Err=%d",
                           g_srvRetryCount, SRV_MAX_RETRIES, g_srvPipeName, err);
               lastSrvErrWarnMs = nowMs;
            }
         }
         else
         {
            //--- Pipe sukses dibuat → reset counter untuk cycle berikutnya
            g_srvRetryCount = 0;
         }
      }
      return;
   }
   if(g_srvConnected) return;
   ConnectNamedPipe(g_srvHandle, 0);
   uchar dummy[1];
   uint bytesRead=0, totalAvail=0, bytesLeft=0;
   if(PeekNamedPipe(g_srvHandle, dummy, 0, bytesRead, totalAvail, bytesLeft))
   {
      g_srvConnected = true;
      g_srvRetryCount = 0;   // v1.36: connection sukses → reset retry counter
      g_metrics.pipeRecon++;
      PrintFormat("PIPE TX: CONNECTED | %s", g_srvPipeName);
   }
}
void HousekeepingClient()
{
   if(g_cliHandle != INVALID_HANDLE_VALUE) return;
   ulong nowMs = GetTickCount64();
   if(g_lastCliAttemptMs > 0 && (nowMs - g_lastCliAttemptMs) < CLI_RETRY_MS) return;
   g_lastCliAttemptMs = nowMs;
   long handle = CreateFileW(g_cliPipeName, GENERIC_READ | GENERIC_WRITE,
                             0, 0, OPEN_EXISTING, 0, 0);
   if(handle == INVALID_HANDLE_VALUE) return;
   g_cliHandle = handle;
   g_metrics.pipeRecon++;
   PrintFormat("PIPE RX: CONNECTED | %s | Handle=%I64d", g_cliPipeName, handle);
}

//+------------------------------------------------------------------+
//| WriteAll — kirim seluruh packet via server pipe                  |
//+------------------------------------------------------------------+
bool WriteAll(uchar &source[], int sourceSize)
{
   if(g_srvHandle == INVALID_HANDLE_VALUE || !g_srvConnected) return false;
   if(sourceSize <= 0) return false;
   uint written = 0;
   if(WriteFile(g_srvHandle, source, (uint)sourceSize, written, 0) &&
      written == (uint)sourceSize)
      return true;
   int err = RtlGetLastWin32Error();
   PrintFormat("PIPE TX: WRITE FAILED | Expected=%d Written=%u | Win32Err=%d",
               sourceSize, written, err);
   CloseServerPipe();
   return false;
}

//+------------------------------------------------------------------+
//| DrainClientPipe — baca semua byte tersedia dari peer (RX)        |
//+------------------------------------------------------------------+
int DrainClientPipe()
{
   if(g_cliHandle == INVALID_HANDLE_VALUE) return 0;
   uchar readBuf[2048];
   uint actualRead = 0;
   int processed = 0;
   while(true)
   {
      uint bytesRead=0, totalAvail=0, bytesLeft=0;
      uchar dummy[1];
      if(!PeekNamedPipe(g_cliHandle, dummy, 0, bytesRead, totalAvail, bytesLeft))
      {
         int err = RtlGetLastWin32Error();
         if(err == 109 || err == 232)
            PrintFormat("PIPE RX: BROKEN_PIPE/NO_DATA (err=%d)", err);
         else
            PrintFormat("PIPE RX: PeekNamedPipe GAGAL | Win32Err=%d", err);
         CloseClientHandle();
         break;
      }
      if(totalAvail == 0) break;
      uint toRead = (totalAvail > 2048) ? 2048 : totalAvail;
      bool ok = ReadFile(g_cliHandle, readBuf, toRead, actualRead, 0);
      if(!ok || actualRead == 0)
      {
         if(!ok)
         {
            int err = RtlGetLastWin32Error();
            PrintFormat("PIPE RX: ReadFile GAGAL | Win32Err=%d", err);
            CloseClientHandle();
         }
         break;
      }
      int oldSize = g_rxSize;
      ArrayResize(g_rxBuffer, oldSize + (int)actualRead);
      for(uint i = 0; i < actualRead; i++)
         g_rxBuffer[oldSize + (int)i] = readBuf[i];
      g_rxSize += (int)actualRead;
   }
   while(g_rxSize >= HB3_PACKET_BYTES)
   {
      if(GetUInt(g_rxBuffer, HB3_OFF_MAGIC) != HB3_PIPE_MAGIC)
      {
         for(int i = 1; i < g_rxSize; i++) g_rxBuffer[i-1] = g_rxBuffer[i];
         g_rxSize--;
         continue;
      }
      if(GetUShort(g_rxBuffer, HB3_OFF_VERSION) != HB3_PIPE_VERSION)
      {
         g_rxSize -= HB3_PACKET_BYTES;
         for(int i = 0; i < g_rxSize; i++)
            g_rxBuffer[i] = g_rxBuffer[HB3_PACKET_BYTES + i];
         ArrayResize(g_rxBuffer, g_rxSize);
         continue;
      }
      if(g_isMaster) ProcessMasterRxPacket();
      else           ProcessSlaveRxPacket();
      processed++;
   }
   return processed;
}

//+------------------------------------------------------------------+
//| MASTER: proses 1 packet RX (ACK / SPEC / STATE dari slave)       |
//+------------------------------------------------------------------+
void ProcessMasterRxPacket()
{
   ushort cmd     = GetUShort(g_rxBuffer, HB3_OFF_CMD);
   ulong  seq     = (ulong)GetUInt(g_rxBuffer, HB3_OFF_SEQ);
   uint   retcode = GetUInt(g_rxBuffer, HB3_OFF_RETCODE);
   uint   state   = GetUInt(g_rxBuffer, HB3_OFF_STATE);
   if(cmd == HB3_CMD_SPEC)
   {
      g_slaveTickValue    = GetDouble(g_rxBuffer, HB3_OFF_TICKVAL);
      g_slaveTickSize     = GetDouble(g_rxBuffer, HB3_OFF_TICKSIZE);
      g_slaveContractSize = GetDouble(g_rxBuffer, HB3_OFF_CONTSIZE);
      if(g_slaveTickSize <= 0) g_slaveTickSize = 1.0;
      g_lastSlaveSpecMs = GetTickCount64();
      g_slaveState = (int)state;
   }
   if(cmd == HB3_CMD_ACK)
   {
      g_ackSeq  = seq;
      g_ackRet  = retcode;
      g_ackTxId = GetULong(g_rxBuffer, HB3_OFF_TXID);
      g_ackRecv = true;
      g_slaveState = (int)state;
   }
   g_rxSize -= HB3_PACKET_BYTES;
   for(int i = 0; i < g_rxSize; i++) g_rxBuffer[i] = g_rxBuffer[HB3_PACKET_BYTES + i];
   ArrayResize(g_rxBuffer, g_rxSize);
}

//+------------------------------------------------------------------+
//| SLAVE: proses 1 packet RX (CMD dari master) + balas ACK          |
//+------------------------------------------------------------------+
void ProcessSlaveRxPacket()
{
   ushort cmd    = GetUShort(g_rxBuffer, HB3_OFF_CMD);
   ulong  seq    = (ulong)GetUInt(g_rxBuffer, HB3_OFF_SEQ);
   uint   isSell = GetUInt(g_rxBuffer, HB3_OFF_ISSELL);
   double lot    = GetDouble(g_rxBuffer, HB3_OFF_LOT);
   double tpPts  = GetDouble(g_rxBuffer, HB3_OFF_TPPOINTS);
   ulong  sess   = GetULong(g_rxBuffer, HB3_OFF_SESSION);
   if(sess != 0 && sess != g_slaveSeenSession)
   {
      if(g_slaveSeenSession != 0)
         PrintFormat("🔄 [Slave] master session berubah: %I64u → %I64u",
                     g_slaveSeenSession, sess);
      g_slaveSeenSession = sess;
      g_slaveLastSeq     = 0;
   }
   uint ret = TRADE_RETCODE_ERROR;
   uint state = HB3_STATE_FLAT;
   if(seq <= g_slaveLastSeq)
   {
      ret = TRADE_RETCODE_DONE;
   }
   else
   {
      if(cmd == HB3_CMD_OPEN)
         ret = SlaveExecuteOpen(isSell == 1, lot, tpPts);
      else if(cmd == HB3_CMD_CLOSE)
         ret = SlaveExecuteClose();
      else if(cmd == HB3_CMD_PING)
         ret = TRADE_RETCODE_DONE;
      g_slaveLastSeq = seq;
   }
   if(g_slaveInPos) state = g_slaveIsSell ? HB3_STATE_POS_SELL : HB3_STATE_POS_BUY;
   ulong cmdTxId = GetULong(g_rxBuffer, HB3_OFF_TXID);
   uchar pkt[];
   BuildPacket(pkt, HB3_CMD_ACK, seq, 0, 0.0, 0.0, ret, state, 0.0, 0.0, 0.0, cmdTxId);
   WriteAll(pkt, HB3_PACKET_BYTES);
   g_rxSize -= HB3_PACKET_BYTES;
   for(int i = 0; i < g_rxSize; i++) g_rxBuffer[i] = g_rxBuffer[HB3_PACKET_BYTES + i];
   ArrayResize(g_rxBuffer, g_rxSize);
}

//+------------------------------------------------------------------+
//| SLAVE: eksekusi OPEN kaki Overlay lokal di broker-2              |
//+------------------------------------------------------------------+
uint SlaveExecuteOpen(bool isSell, double lot, double tpPoints)
{
   if(g_slaveInPos && g_slaveIsSell != isSell)
   {
      PrintFormat("⚠️ Slave OPEN ditolak — arah BERLAWANAN");
      return TRADE_RETCODE_ERROR;
   }
   lot = NormalizeLot(g_overlaySym, lot);
   if(lot <= 0) return TRADE_RETCODE_ERROR;
   double tp = 0.0;
   if(tpPoints > 0)
   {
      double pt = SymbolInfoDouble(g_overlaySym, SYMBOL_POINT);
      symOverlay.RefreshRates();
      double askO = symOverlay.Ask(), bidO = symOverlay.Bid();
      tp = isSell ? (bidO - tpPoints * pt) : (askO + tpPoints * pt);
   }
   string cmt = isSell ? "HB-SELL-O(slv)" : "HB-BUY-O(slv)";
   trade.SetTypeFilling(GetSupportedFilling(g_overlaySym));
   bool ok;
   if(isSell) ok = trade.Sell(lot, g_overlaySym, 0, 0, tp, cmt);
   else       ok = trade.Buy (lot, g_overlaySym, 0, 0, tp, cmt);
   if(!ok)
   {
      PrintFormat("❌ Slave OPEN Overlay gagal | ret=%u %s",
                  trade.ResultRetcode(), trade.ResultRetcodeDescription());
      return trade.ResultRetcode();
   }
   g_slaveInPos  = true;
   g_slaveIsSell = isSell;
   LogTradeResult("Slave OPEN Overlay", true);
   SaveState();
   return TRADE_RETCODE_DONE;
}

//+------------------------------------------------------------------+
//| SLAVE: eksekusi CLOSE semua posisi magic pada Overlay            |
//+------------------------------------------------------------------+
uint SlaveExecuteClose()
{
   bool c = CloseMagicPositions(g_overlaySym);
   g_slaveInPos = false;
   SaveState();
   return c ? TRADE_RETCODE_DONE : TRADE_RETCODE_ERROR;
}

//+------------------------------------------------------------------+
//| SLAVE: kirim SPEC (specs Overlay) ke master via server pipe      |
//+------------------------------------------------------------------+
void PipeWriteSlaveSpec()
{
   if(InpDataSource != DATA_PIPE) return;
   if(g_srvHandle == INVALID_HANDLE_VALUE || !g_srvConnected) return;
   double tv = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_VALUE);
   double ts = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_SIZE);
   double cs = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_CONTRACT_SIZE);
   uint state = g_slaveInPos ? (g_slaveIsSell ? HB3_STATE_POS_SELL : HB3_STATE_POS_BUY)
                              : HB3_STATE_FLAT;
   uchar pkt[];
   BuildPacket(pkt, HB3_CMD_SPEC, 0, 0, 0.0, 0.0, 0, state, tv, ts, cs, 0);
   WriteAll(pkt, HB3_PACKET_BYTES);
}

//+------------------------------------------------------------------+
//| MASTER: kirim perintah ke slave, tunggu ACK busy-wait            |
//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
//| ASYNC SEND — kirim packet, set pending, return langsung          |
//|   Return true  = packet terkirim, ack pending (cek di PipePoll)  |
//|   Return false = WriteAll gagal (pipe broken) → caller rollback |
//+------------------------------------------------------------------+
bool PipeSendCommand(ushort cmd, bool isSellSide, double lot, double tpPoints,
                     ulong timeoutMs, bool isAveraging, bool isRepairClose)
{
   g_cmdSeq++;
   ulong seq = g_cmdSeq;
   ulong txId = ++g_txSeq;
   uchar pkt[];
   BuildPacket(pkt, cmd, seq, (isSellSide ? 1u : 0u), lot, tpPoints, 0, 0,
               0.0, 0.0, 0.0, txId);
   if(!WriteAll(pkt, HB3_PACKET_BYTES))
   {
      PrintFormat("❌ PipeSend: TX gagal (cmd=%u)", cmd);
      return false;
   }
   PrintFormat("📡 Pipe CMD terkirim: cmd=%u seq=%I64u txid=%I64u (async)", cmd, seq, txId);
   g_pipe.phase          = (cmd == HB3_CMD_OPEN) ? PP_OPEN_SENT : PP_CLOSE_SENT;
   g_pipe.cmd            = cmd;
   g_pipe.seq            = seq;
   g_pipe.txId           = txId;
   g_pipe.isSellSide     = isSellSide;
   g_pipe.lot            = lot;
   g_pipe.tpPoints       = tpPoints;
   g_pipe.startMs        = GetTickCount64();
   g_pipe.timeoutMs      = timeoutMs;
   g_pipe.isAveraging    = isAveraging;
   g_pipe.isRepairClose  = isRepairClose;
   return true;
}

//+------------------------------------------------------------------+
//| PIPE POLL — cek ack/timeout, dipanggil tiap OnTick (master PIPE)  |
//|   Menggantikan loop blocking `while+Sleep(1)` hingga timeoutMs.  |
//|   Tiap OnTick = 1 iterasi non-blocking; ack biasanya <100ms.     |
//+------------------------------------------------------------------+
void PipePoll()
{
   if(g_pipe.phase == PP_IDLE) return;
   //--- pump pipe I/O (sama dengan loop lama, tanpa Sleep)
   HousekeepingServer();
   HousekeepingClient();
   DrainClientPipe();

   ulong nowMs = GetTickCount64();
   bool  ackMatched = (g_ackRecv && g_ackSeq == g_pipe.seq && g_ackTxId == g_pipe.txId);
   bool  timedOut  = (nowMs - g_pipe.startMs) >= g_pipe.timeoutMs;

   if(!ackMatched && !timedOut) return;  // masih menunggu

   bool ackOk = false;
   if(ackMatched)
   {
      ackOk = (g_ackRet == TRADE_RETCODE_DONE || g_ackRet == TRADE_RETCODE_DONE_PARTIAL);
      g_ackRecv = false;
      PrintFormat("%s Pipe ack %s | seq=%I64u txid=%I64u | ret=%u",
                  (ackOk ? "✅" : "❌"), (ackOk ? "OK" : "FAIL"),
                  g_pipe.seq, g_pipe.txId, g_ackRet);
   }
   else
   {
      g_metrics.ackTo++;
      PrintFormat("⚠️ Pipe ack TIMEOUT | seq=%I64u | phase=%d", g_pipe.seq, g_pipe.phase);
   }

   //--- Transisi phase
   if(g_pipe.phase == PP_OPEN_SENT)
   {
      if(ackOk)
      {
         // OPEN sukses → sinyalkan HandlePipeResult untuk transisi g_inXPos
         g_pipeResult            = PR_OPEN_OK;
         g_pipeResultIsSell      = g_pipe.isSellSide;
         g_pipeResultIsAveraging = g_pipe.isAveraging;
         g_pipe.phase = PP_IDLE;
      }
      else
      {
         // OPEN gagal → rollback kaki-1 Main + kirim CLOSE cancel ke slave
         PrintFormat("🔄 OPEN gagal → rollback kaki-1 + kirim CLOSE cancel");
         g_metrics.orphanDet++;
         g_metrics.orphanDetMs = nowMs;
         CloseMagicPositions(g_mainSym);
         g_metrics.orphanFix++;
         if(g_metrics.orphanDetMs > 0)
            g_metrics.lastRecoverLatencyMs = nowMs - g_metrics.orphanDetMs;
         SaveState();

         g_cmdSeq++;
         ulong cancelSeq = g_cmdSeq;
         ulong cancelTxId = ++g_txSeq;
         uchar pkt[];
         BuildPacket(pkt, HB3_CMD_CLOSE, cancelSeq, (g_pipe.isSellSide ? 1u : 0u),
                     0.0, 0.0, 0, 0, 0.0, 0.0, 0.0, cancelTxId);
         if(WriteAll(pkt, HB3_PACKET_BYTES))
         {
            g_pipe.phase   = PP_OPEN_CANCEL_SENT;
            g_pipe.seq     = cancelSeq;
            g_pipe.txId    = cancelTxId;
            g_pipe.startMs = nowMs;
            // timeout cancel = sama dengan OPEN
         }
         else
         {
            PrintFormat("❌ CLOSE cancel TX gagal → g_pendingSlaveClose=true");
            g_pendingSlaveClose = true;
            g_pipeResult            = PR_OPEN_FAIL;
            g_pipeResultIsSell      = g_pipe.isSellSide;
            g_pipeResultIsAveraging = g_pipe.isAveraging;
            g_pipe.phase = PP_IDLE;
         }
      }
   }
   else if(g_pipe.phase == PP_OPEN_CANCEL_SENT)
   {
      // Cancel CLOSE selesai (OK atau timeout)
      if(!ackOk)
      {
         g_pendingSlaveClose = true;
         PrintFormat("⚠️ Cancel CLOSE gagal/timeout → g_pendingSlaveClose=true");
      }
      g_pipeResult            = PR_OPEN_FAIL;
      g_pipeResultIsSell      = g_pipe.isSellSide;
      g_pipeResultIsAveraging = g_pipe.isAveraging;
      g_pipe.phase = PP_IDLE;
   }
   else if(g_pipe.phase == PP_CLOSE_SENT)
   {
      if(ackOk)
      {
         g_pipeResult = PR_CLOSE_OK;
         if(g_pipe.isRepairClose && g_pendingSlaveClose && g_slaveState == HB3_STATE_FLAT)
         {
            g_pendingSlaveClose = false;
            g_metrics.orphanFix++;
            SaveState();
            PrintFormat("✅ Repair CLOSE OK → g_pendingSlaveClose cleared");
         }
      }
      else
      {
         g_pendingSlaveClose = true;
         g_pipeResult = PR_CLOSE_FAIL;
         if(g_pipe.isRepairClose)
         {
            g_metrics.orphanDet++;
            g_metrics.orphanDetMs = nowMs;
         }
         PrintFormat("⚠️ CLOSE gagal/timeout → g_pendingSlaveClose=true");
      }
      g_pipe.phase = PP_IDLE;
   }
}

//+------------------------------------------------------------------+
//| HandlePipeResult — konsumsi g_pipeResult, transisi FSM state     |
//|   Dipanggil di OnTick SETELAH PipePoll, SEBELUM ProcessSignalFSM. |
//+------------------------------------------------------------------+
void HandlePipeResult()
{
   ENUM_PIPE_RESULT r      = g_pipeResult;
   bool             isSell = g_pipeResultIsSell;
   bool             isAvg  = g_pipeResultIsAveraging;
   g_pipeResult = PR_NONE;

   if(r == PR_OPEN_OK)
   {
      if(!isAvg)
      {
         if(isSell) g_inSellPos = true;
         else       g_inBuyPos  = true;
      }
      if(isSell) { g_armedSell = false; g_armedSellBarsAgo = 0; }
      else       { g_armedBuy  = false; g_armedBuyBarsAgo  = 0; }
      SaveState();
      PrintFormat("✅ OPEN ack resolved: %s%s pos confirmed",
                  (isSell ? "SELL" : "BUY"), (isAvg ? " (avg)" : " (new)"));
   }
   else if(r == PR_OPEN_FAIL)
   {
      // kaki-1 sudah di-rollback di PipePoll; reset armed + cooldown (anti re-entry)
      if(isSell) { g_armedSell = false; g_armedSellBarsAgo = 0; g_armedSellExpired = true; }
      else       { g_armedBuy  = false; g_armedBuyBarsAgo  = 0; g_armedBuyExpired  = true; }
      g_cooldownLeft   = g_cooldownBars;
      g_cooldownSetBar = g_lastProcessedBar;
      SaveState();
      PrintFormat("❌ OPEN ack resolved: FAIL — armed reset + cooldown");
   }
   else if(r == PR_CLOSE_OK)
   {
      // FSM sudah clear g_inXPos saat CloseBasisPosition (sinkron kaki-1)
      PrintFormat("✅ CLOSE ack resolved: OK");
   }
   else if(r == PR_CLOSE_FAIL)
   {
      // g_pendingSlaveClose sudah di-set di PipePoll; MasterRepairCheck retry
      PrintFormat("⚠️ CLOSE ack resolved: FAIL — pendingSlaveClose=true");
   }
}

//+------------------------------------------------------------------+
//| SLAVE: poll perintah master (dipanggil di OnTimer)               |
//+------------------------------------------------------------------+
void PipePollSlave()
{
   HousekeepingServer();
   HousekeepingClient();
   DrainClientPipe();
   PipeWriteSlaveSpec();
}

//+------------------------------------------------------------------+
//| v1.38 EXTERNAL BRAIN — PIPE EXT + HEARTBEAT + FAIL-SAFE          |
//|   Spesifikasi: SPEK_Fase3a_v1.38_ExternalBrain_dan_DataFeeder.md |
//|   Pipe EXT TERPISAH dari pipe trade v3 (packet v4, 160 byte,     |
//|   byte 0-87 identik v3). EA = server duplex 1 instance; Python   |
//|   brain = client. Duplikasi infra v3 disengaja (nol sentuhan ke  |
//|   fungsi produksi v3). Mode: BM_FRESH/BM_STALE/BM_EMERGENCY.     |
//+------------------------------------------------------------------+

//+------------------------------------------------------------------+
//| Buat folder induk bertingkat (FolderCreate tidak recursive)      |
//+------------------------------------------------------------------+
void CreatePathDirs(const string path)
{
   int pos = 0;
   while(true)
   {
      int p1 = StringFind(path, "/", pos);
      int p2 = StringFind(path, "\\", pos);
      int p = -1;
      if(p1 >= 0 && (p2 < 0 || p1 < p2)) p = p1;
      else if(p2 >= 0)                   p = p2;
      if(p <= 0) break;
      string sub = StringSubstr(path, 0, p);
      if(StringFind(sub, ":") < 0)
         FolderCreate(sub, 0);
      pos = p + 1;
   }
}

//+------------------------------------------------------------------+
//| Nama mode brain utk log                                          |
//+------------------------------------------------------------------+
string BrainModeName(ENUM_BRAIN_MODE m)
{
   switch(m)
   {
      case BM_FRESH:     return "FRESH";
      case BM_STALE:     return "STALE";
      case BM_EMERGENCY: return "EMERGENCY";
   }
   return "OFF";
}

//+------------------------------------------------------------------+
//| PIPE EXT: server lifecycle (duplikat infra v3 dgn handle sendiri)|
//+------------------------------------------------------------------+
void ExtCloseServerPipe()
{
   if(g_extSrvHandle != INVALID_HANDLE_VALUE)
   {
      CloseHandle(g_extSrvHandle);
      g_extSrvHandle = INVALID_HANDLE_VALUE;
   }
   g_extConnected = false;
}
bool CreateExtServerPipeCore(bool verbose)
{
   ExtCloseServerPipe();
   g_extSrvHandle = CreateNamedPipeW(g_extPipeName, PIPE_ACCESS_DUPLEX,
                                     PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_NOWAIT,
                                     1, 65536, 65536, 0, 0);
   if(g_extSrvHandle == INVALID_HANDLE_VALUE)
   {
      if(verbose)
      {
         int err = RtlGetLastWin32Error();
         PrintFormat("PIPE EXT: CreateNamedPipeW GAGAL | %s | Win32Err=%d (%s)",
                     g_extPipeName, err, Win32ErrorText(err));
      }
      return false;
   }
   return true;
}
void HousekeepingServerExt()
{
   if(g_extSrvHandle == INVALID_HANDLE_VALUE)
   {
      //--- cap retry create (SRV_MAX_RETRIES_EXT) — BUKAN fail-safe brain-down;
      //    fail-safe brain = heartbeat monitor (ExtHeartbeatCheck)
      if(g_extRetryCount >= SRV_MAX_RETRIES_EXT)
      {
         static ulong lastExtFailMs = 0;
         ulong nowMs = GetTickCount64();
         if(nowMs - lastExtFailMs >= 30000)
         {
            PrintFormat("❌ PIPE EXT: server GAGAL setelah %d retry, berhenti retry. Pipe=%s",
                        SRV_MAX_RETRIES_EXT, g_extPipeName);
            lastExtFailMs = nowMs;
         }
         return;
      }
      ulong nowMs = GetTickCount64();
      if(g_lastExtCreateMs == 0 || (nowMs - g_lastExtCreateMs) >= SRV_RECREATE_MS)
      {
         g_lastExtCreateMs = nowMs;
         g_extRetryCount++;
         if(CreateExtServerPipeCore(false))
            g_extRetryCount = 0;
      }
      return;
   }
   if(g_extConnected) return;
   ConnectNamedPipe(g_extSrvHandle, 0);
   uchar dummy[1];
   uint bytesRead = 0, totalAvail = 0, bytesLeft = 0;
   if(PeekNamedPipe(g_extSrvHandle, dummy, 0, bytesRead, totalAvail, bytesLeft))
   {
      g_extConnected = true;
      g_extRetryCount = 0;
      PrintFormat("PIPE EXT: CONNECTED | %s", g_extPipeName);
   }
}
bool ExtWriteAll(uchar &source[], int sourceSize)
{
   if(g_extSrvHandle == INVALID_HANDLE_VALUE || !g_extConnected) return false;
   if(sourceSize <= 0) return false;
   uint written = 0;
   if(WriteFile(g_extSrvHandle, source, (uint)sourceSize, written, 0) &&
      written == (uint)sourceSize)
      return true;
   int err = RtlGetLastWin32Error();
   PrintFormat("PIPE EXT: WRITE FAILED | Expected=%d Written=%u | Win32Err=%d (%s)",
               sourceSize, written, err, Win32ErrorText(err));
   ExtCloseServerPipe();
   return false;
}

//+------------------------------------------------------------------+
//| EXT: baca semua byte dari client (pipe duplex — server handle)   |
//|   Berbeda dari v3 (dua pipe satu arah), EXT pakai SATU pipe      |
//|   duplex: EA baca & tulis lewat handle server yang sama.         |
//+------------------------------------------------------------------+
int DrainExtPipe()
{
   if(g_extSrvHandle == INVALID_HANDLE_VALUE || !g_extConnected) return 0;
   uchar readBuf[2048];
   uint actualRead = 0;
   int processed = 0;
   while(true)
   {
      uint bytesRead = 0, totalAvail = 0, bytesLeft = 0;
      uchar dummy[1];
      if(!PeekNamedPipe(g_extSrvHandle, dummy, 0, bytesRead, totalAvail, bytesLeft))
      {
         int err = RtlGetLastWin32Error();
         PrintFormat("PIPE EXT: PeekNamedPipe GAGAL | Win32Err=%d (%s) — client disconnect",
                     err, Win32ErrorText(err));
         ExtCloseServerPipe();
         break;
      }
      if(totalAvail == 0) break;
      uint toRead = (totalAvail > 2048) ? 2048 : totalAvail;
      bool ok = ReadFile(g_extSrvHandle, readBuf, toRead, actualRead, 0);
      if(!ok || actualRead == 0)
      {
         if(!ok)
         {
            int err = RtlGetLastWin32Error();
            PrintFormat("PIPE EXT: ReadFile GAGAL | Win32Err=%d", err);
            ExtCloseServerPipe();
         }
         break;
      }
      int oldSize = g_extRxSize;
      ArrayResize(g_extRxBuffer, oldSize + (int)actualRead);
      for(uint i = 0; i < actualRead; i++)
         g_extRxBuffer[oldSize + (int)i] = readBuf[i];
      g_extRxSize += (int)actualRead;
   }
   //--- framing packet v4 (160 byte, magic-scan seperti v3)
   while(g_extRxSize >= EXT_PACKET_BYTES)
   {
      if(GetUInt(g_extRxBuffer, HB3_OFF_MAGIC) != EXT_PIPE_MAGIC)
      {
         for(int i = 1; i < g_extRxSize; i++) g_extRxBuffer[i-1] = g_extRxBuffer[i];
         g_extRxSize--;
         continue;
      }
      if(GetUShort(g_extRxBuffer, HB3_OFF_VERSION) != EXT_PIPE_VERSION)
      {
         //--- versi beda → buang 1 frame penuh (spec: silent-drop dgn log throttle)
         static ulong lastVerWarnMs = 0;
         ulong nowMs = GetTickCount64();
         if(nowMs - lastVerWarnMs >= 10000)
         {
            PrintFormat("⚠️ PIPE EXT: versi packet peer %u != %d — frame dibuang",
                        GetUShort(g_extRxBuffer, HB3_OFF_VERSION), EXT_PIPE_VERSION);
            lastVerWarnMs = nowMs;
         }
         g_extRxSize -= EXT_PACKET_BYTES;
         for(int i = 0; i < g_extRxSize; i++)
            g_extRxBuffer[i] = g_extRxBuffer[EXT_PACKET_BYTES + i];
         ArrayResize(g_extRxBuffer, g_extRxSize);
         continue;
      }
      ProcessExtRxPacket();
      processed++;
   }
   return processed;
}

//+------------------------------------------------------------------+
//| EXT: build packet v4 (160 byte)                                  |
//|   Offset 0-87 layout v3 (LOT@16 = lotMain, TPPOINTS@24 dipakai   |
//|   sbg lotOver); field brain baru mulai offset 88.                |
//+------------------------------------------------------------------+
void BuildExtPacket(uchar &buf[], ushort cmd, ulong seq, uint isSell,
                    double lotMain, double lotOver, uint retcode, uint state,
                    ulong magic52, double confidence, uint regime,
                    uint brainStatus, uint modelVer, ulong hbTsMs,
                    uint execVer, uint reason, ulong txId)
{
   ArrayResize(buf, EXT_PACKET_BYTES);
   ArrayInitialize(buf, 0);
   PutUInt  (buf, HB3_OFF_MAGIC,      EXT_PIPE_MAGIC);
   PutUShort(buf, HB3_OFF_VERSION,    EXT_PIPE_VERSION);
   PutUShort(buf, HB3_OFF_CMD,        cmd);
   PutUInt  (buf, HB3_OFF_SEQ,        (uint)seq);
   PutUInt  (buf, HB3_OFF_ISSELL,     isSell);
   PutDouble(buf, HB3_OFF_LOT,        lotMain);
   PutDouble(buf, HB3_OFF_TPPOINTS,   lotOver);
   PutUInt  (buf, HB3_OFF_RETCODE,    retcode);
   PutUInt  (buf, HB3_OFF_STATE,      state);
   //--- TICKVAL/TICKSIZE/CONTSIZE (40..63) reserved = 0
   PutULong (buf, HB3_OFF_SENTMS,     (ulong)GetTickCount64());
   PutULong (buf, HB3_OFF_SESSION,    g_extBrainSession);
   PutULong (buf, HB3_OFF_TXID,       txId);
   PutULong (buf, EXT_OFF_MAGIC52,    magic52);
   PutDouble(buf, EXT_OFF_CONFIDENCE, confidence);
   PutUInt  (buf, EXT_OFF_REGIME,     regime);
   PutUInt  (buf, EXT_OFF_BRAINSTATUS, brainStatus);
   PutUInt  (buf, EXT_OFF_MODELVER,   modelVer);
   PutULong (buf, EXT_OFF_HBTSMS,     hbTsMs);
   PutUInt  (buf, EXT_OFF_EXECVER,    execVer);
   PutUInt  (buf, EXT_OFF_REASON,     reason);
}
void ExtConsumePacket()
{
   g_extRxSize -= EXT_PACKET_BYTES;
   for(int i = 0; i < g_extRxSize; i++)
      g_extRxBuffer[i] = g_extRxBuffer[EXT_PACKET_BYTES + i];
   ArrayResize(g_extRxBuffer, g_extRxSize);
}

//+------------------------------------------------------------------+
//| EXT: build + kirim ACK (SEQ+TXID echo, RETCODE, REASON, STATE)   |
//+------------------------------------------------------------------+
void ExtBuildAndSendAck(ulong seq, ulong txId, uint ret, uint reason)
{
   uint state = HB3_STATE_FLAT;
   if(g_inSellPos)      state = HB3_STATE_POS_SELL;
   else if(g_inBuyPos)  state = HB3_STATE_POS_BUY;
   uchar pkt[];
   BuildExtPacket(pkt, EXT_CMD_ACK, seq, 0, 0.0, 0.0, ret, state,
                  (ulong)g_magic, 0.0, 0, 0, 0, 0, EXT_EXEC_VER, reason, txId);
   ExtWriteAll(pkt, EXT_PACKET_BYTES);
   g_extLastAckSeq = seq;
   g_extLastReason = (int)reason;
}

//+------------------------------------------------------------------+
//| EXT: eksekusi OPEN dari brain — kaki LOKAL saja                  |
//|   DATA_LOCAL → kedua kaki (Main lotMain + Overlay lotOver)       |
//|   DATA_PIPE  → kaki milik terminal ini (master=Main, slave=Overlay)|
//|   Return false + reason utk ACK REJECT (gate P2a/P4/P5/PriceMode,|
//|   guard state, cooldown, EnableSignals).                         |
//+------------------------------------------------------------------+
bool ExtExecuteOpen(bool isSellSide, double lotMain, double lotOver, uint &reason)
{
   reason = EXT_REASON_NONE;
   //--- InpEnableSignals=false di mode EXT = blok entry (fail-safe tetap jalan)
   if(!InpEnableSignals) { reason = EXT_REASON_STATE; return false; }
   //--- cooldown P5 aktif (anti re-entry beruntun)
   if(g_cooldownLeft > 0) { reason = EXT_REASON_STATE; return false; }

   bool pipeSlave = (InpDataSource == DATA_PIPE && !g_isMaster);

   //--- lot per role + cap + normalisasi broker
   double normMain = NormalizeLot(g_mainSym, lotMain);
   double normOver = 0.0;
   if(pipeSlave || InpDataSource == DATA_LOCAL)
      normOver = NormalizeLot(g_overlaySym, lotOver);
   if(InpBrainMaxLotMain > 0.0 && lotMain > InpBrainMaxLotMain)
   { reason = EXT_REASON_LOT; return false; }
   if(normMain <= 0.0) { reason = EXT_REASON_LOT; return false; }
   if((pipeSlave || InpDataSource == DATA_LOCAL) && normOver <= 0.0)
   { reason = EXT_REASON_LOT; return false; }

   //--- cross-validate gate (spec §5) — fail pertama menentukan REASON
   if(InpBrainCrossValidate)
   {
      if(InpBrainCrossMR && !MRSeparatorFilterOK())
      { reason = EXT_REASON_MR; return false; }
      if(InpBrainCrossAgg && !AggEntryAllowed(normMain))
      { reason = EXT_REASON_AGG; return false; }
      if(InpBrainCrossLiquidity && !LiquidityFilterOK())
      { reason = EXT_REASON_LIQ; return false; }
      if(InpBrainCrossPriceMode && !PriceModeAllowsEntry(isSellSide))
      { reason = EXT_REASON_PRICEMODE; return false; }
   }

   //--- guard state: arah berlawanan saat in-pos → harus CLOSE dulu;
   //    averaging hanya bila InpAllowAveraging
   bool inSell = g_inSellPos, inBuy = g_inBuyPos;
   if((inSell && !isSellSide) || (inBuy && isSellSide))
   { reason = EXT_REASON_STATE; return false; }
   bool isAveraging = (isSellSide && inSell) || (!isSellSide && inBuy);
   if(isAveraging && !InpAllowAveraging)
   { reason = EXT_REASON_STATE; return false; }

   //--- eksekusi kaki lokal
   trade.SetTypeFilling(GetSupportedFilling(g_mainSym));
   if(pipeSlave)
   {
      //--- kaki Overlay milik terminal ini (lotOver)
      double tpO = 0.0;
      if(InpTPpoints > 0)
      {
         double ptO = SymbolInfoDouble(g_overlaySym, SYMBOL_POINT);
         symOverlay.RefreshRates();
         tpO = isSellSide ? (symOverlay.Bid() - InpTPpoints * ptO)
                          : (symOverlay.Ask() + InpTPpoints * ptO);
      }
      string cmt = isSellSide ? "HB-EXT-S-O(slv)" : "HB-EXT-B-O(slv)";
      trade.SetTypeFilling(GetSupportedFilling(g_overlaySym));
      bool ok = isSellSide ? trade.Sell(normOver, g_overlaySym, 0, 0, tpO, cmt)
                           : trade.Buy (normOver, g_overlaySym, 0, 0, tpO, cmt);
      LogTradeResult("EXT OPEN Overlay (slave)", ok);
      if(!ok) { reason = EXT_REASON_EXEC; return false; }   // v1.38.1: broker, bukan state
   }
   else
   {
      //--- kaki Main
      double tpMain = 0.0;
      if(InpTPpoints > 0)
      {
         double ptM = SymbolInfoDouble(g_mainSym, SYMBOL_POINT);
         symMain.RefreshRates();
         tpMain = isSellSide ? (symMain.Ask() + InpTPpoints * ptM)
                             : (symMain.Bid() - InpTPpoints * ptM);
      }
      string cmtM = isSellSide ? "HB-EXT-S-M" : "HB-EXT-B-M";
      bool ok1 = isSellSide ? trade.Sell(normMain, g_mainSym, 0, 0, tpMain, cmtM)
                            : trade.Buy (normMain, g_mainSym, 0, 0, tpMain, cmtM);
      LogTradeResult("EXT OPEN Main", ok1);
      if(!ok1) { reason = EXT_REASON_EXEC; return false; }  // v1.38.1: broker, bukan state

      if(InpDataSource == DATA_LOCAL)
      {
         //--- leg-2 Overlay + rollback leg-1 bila gagal (pola OpenBasisPosition LOCAL)
         double tpO = 0.0;
         if(InpTPpoints > 0)
         {
            double ptO = SymbolInfoDouble(g_overlaySym, SYMBOL_POINT);
            symOverlay.RefreshRates();
            tpO = isSellSide ? (symOverlay.Bid() - InpTPpoints * ptO)
                             : (symOverlay.Ask() + InpTPpoints * ptO);
         }
         string cmtO = isSellSide ? "HB-EXT-S-O" : "HB-EXT-B-O";
         bool ok2 = isSellSide ? trade.Sell(normOver, g_overlaySym, 0, 0, tpO, cmtO)
                               : trade.Buy (normOver, g_overlaySym, 0, 0, tpO, cmtO);
         uint ret2 = trade.ResultRetcode();
         if(!ok2 && (ret2 == TRADE_RETCODE_REQUOTE || ret2 == TRADE_RETCODE_PRICE_CHANGED ||
                     ret2 == TRADE_RETCODE_PRICE_OFF))
         {
            symOverlay.RefreshRates();
            ok2 = isSellSide ? trade.Sell(normOver, g_overlaySym, 0, 0, tpO, cmtO)
                             : trade.Buy (normOver, g_overlaySym, 0, 0, tpO, cmtO);
         }
         LogTradeResult("EXT OPEN Overlay (LOCAL)", ok2);
         if(!ok2)
         {
            //--- v1.38.1: rollback leg-1 dilog eksplisit (terbukti penting saat USOILZ6 expired)
            PrintFormat("⚠️ [EXT] rollback leg-1 (main %s %.2f lot) — leg-2 overlay gagal (ret=%u)",
                        g_mainSym, normMain, trade.ResultRetcode());
            CloseMagicPositions(g_mainSym);   // rollback leg-1
            reason = EXT_REASON_EXEC;
            return false;
         }
      }
      //--- DATA_PIPE master: kaki Overlay dieksekusi EA terminal lain (Brain B → EA B)
   }

   //--- transisi FSM executor + persist
   if(isSellSide) g_inSellPos = true;
   else           g_inBuyPos  = true;
   SaveState();
   return true;
}

//+------------------------------------------------------------------+
//| EXT: eksekusi CLOSE dari brain / failover / z-stop (kaki lokal)  |
//+------------------------------------------------------------------+
bool ExtExecuteClose(bool isSellSide, uint &reason)
{
   reason = EXT_REASON_NONE;
   //--- P5 loss-aware: capture P/L sebelum close
   CaptureClosedPnL();
   bool cM = true, cO = true;
   if(InpDataSource == DATA_LOCAL)
   {
      cM = CloseMagicPositions(g_mainSym);
      cO = CloseMagicPositions(g_overlaySym);
   }
   else if(g_isMaster)
      cM = CloseMagicPositions(g_mainSym);
   else
      cO = CloseMagicPositions(g_overlaySym);
   if(!cM || !cO)
   { reason = EXT_REASON_EXEC; return false; }   // v1.38.1: kegagalan close = broker, bukan state
   g_inSellPos = false;
   g_inBuyPos  = false;
   g_armedSell = false; g_armedSellBarsAgo = 0;
   g_armedBuy  = false; g_armedBuyBarsAgo  = 0;
   //--- P5: cooldown tetap jalan setelah exit
   g_cooldownLeft   = EffectiveCooldown();
   g_cooldownSetBar = g_lastProcessedBar;
   SaveState();
   PrintFormat("🧠 [EXT] CLOSE %s dieksekusi (kaki lokal)", (isSellSide ? "SELL" : "BUY"));
   return true;
}

//+------------------------------------------------------------------+
//| EXT: proses 1 packet v4 dari brain + balas ACK                   |
//|   PING: handshake (tidak menyentuh lastSeq). OPEN/CLOSE: SEQ     |
//|   monotonik (replay → ACK DONE tanpa eksekusi). OPEN reject bila |
//|   mode != FRESH / belum PING / magic mismatch / gate / state.    |
//+------------------------------------------------------------------+
void ProcessExtRxPacket()
{
   ushort cmd     = GetUShort (g_extRxBuffer, HB3_OFF_CMD);
   ulong  seq     = (ulong)GetUInt  (g_extRxBuffer, HB3_OFF_SEQ);
   uint   isSell  = GetUInt  (g_extRxBuffer, HB3_OFF_ISSELL);
   double lotMain = GetDouble(g_extRxBuffer, HB3_OFF_LOT);
   double lotOver = GetDouble(g_extRxBuffer, HB3_OFF_TPPOINTS);
   ulong  sess    = GetULong (g_extRxBuffer, HB3_OFF_SESSION);
   ulong  txId    = GetULong (g_extRxBuffer, HB3_OFF_TXID);
   ulong  magic52 = GetULong (g_extRxBuffer, EXT_OFF_MAGIC52);
   double conf    = GetDouble(g_extRxBuffer, EXT_OFF_CONFIDENCE);
   uint   regime  = GetUInt  (g_extRxBuffer, EXT_OFF_REGIME);
   uint   bStat   = GetUInt  (g_extRxBuffer, EXT_OFF_BRAINSTATUS);
   uint   modelV  = GetUInt  (g_extRxBuffer, EXT_OFF_MODELVER);

   //--- deteksi restart brain (SESSION berubah) → reset seq + wajib PING
   if(sess != 0 && sess != g_extBrainSession)
   {
      if(g_extBrainSession != 0)
         PrintFormat("🔄 [EXT] brain session berubah: %I64u → %I64u (wajib PING ulang)",
                     g_extBrainSession, sess);
      g_extBrainSession = sess;
      g_extLastSeq      = 0;
      g_extNeedPing     = true;
   }

   if(cmd == EXT_CMD_PING)
   {
      g_extNeedPing = false;
      PrintFormat("🧠 [EXT] PING | brain_status=%u model=%u conf=%.2f regime=%u",
                  bStat, modelV, conf, regime);
      ExtBuildAndSendAck(seq, txId, TRADE_RETCODE_DONE, EXT_REASON_NONE);
      ExtConsumePacket();
      return;
   }

   if(cmd != EXT_CMD_OPEN && cmd != EXT_CMD_CLOSE)
   {
      //--- cmd reserved/tak dikenal → ACK ERROR (brain tahu & bisa koreksi)
      PrintFormat("⚠️ [EXT] cmd tak dikenal=%u (seq=%I64u) — diabaikan", cmd, seq);
      ExtBuildAndSendAck(seq, txId, TRADE_RETCODE_ERROR, EXT_REASON_STATE);
      ExtConsumePacket();
      return;
   }

   //--- OPEN/CLOSE: idempotensi SEQ — replay → ACK DONE tanpa eksekusi (spec R7)
   if(seq <= g_extLastSeq)
   {
      PrintFormat("ℹ️ [EXT] SEQ replay seq=%I64u <= last=%I64u → ACK DONE tanpa eksekusi",
                  seq, g_extLastSeq);
      ExtBuildAndSendAck(seq, txId, TRADE_RETCODE_DONE, EXT_REASON_NONE);
      ExtConsumePacket();
      return;
   }
   g_extLastSeq = seq;   // advance on attempt (brain wajib naikkan seq utk retry)

   uint ret    = TRADE_RETCODE_DONE;
   uint reason = EXT_REASON_NONE;

   if(cmd == EXT_CMD_OPEN)
   {
      if(g_brainMode != BM_FRESH)
      { ret = TRADE_RETCODE_ERROR; reason = EXT_REASON_HBSTALE; }
      else if(g_extNeedPing)
      { ret = TRADE_RETCODE_ERROR; reason = EXT_REASON_SEQ; }
      else if(magic52 != (ulong)g_magic)
      {
         PrintFormat("⚠️ [EXT] OPEN magic mismatch: packet=%I64u EA=%I64u", magic52, (ulong)g_magic);
         ret = TRADE_RETCODE_ERROR; reason = EXT_REASON_STATE;
      }
      else if(ExtExecuteOpen(isSell == 1, lotMain, lotOver, reason))
         ret = TRADE_RETCODE_DONE;
      else
         ret = TRADE_RETCODE_ERROR;
      if(ret == TRADE_RETCODE_DONE)
         PrintFormat("🧠 [EXT] OPEN %s OK | seq=%I64u lotM=%.2f lotO=%.2f conf=%.2f regime=%u",
                     (isSell == 1 ? "SELL" : "BUY"), seq, lotMain, lotOver, conf, regime);
   }
   else // EXT_CMD_CLOSE
   {
      if(ExtExecuteClose(isSell == 1, reason))
         ret = TRADE_RETCODE_DONE;
      else
         ret = TRADE_RETCODE_ERROR;
   }

   ExtBuildAndSendAck(seq, txId, ret, reason);
   ExtConsumePacket();
}

//+------------------------------------------------------------------+
//| EXT: pump pipe (tiap tick + OnTimer)                             |
//+------------------------------------------------------------------+
void ExtPump()
{
   if(!g_extActive) return;
   HousekeepingServerExt();
   DrainExtPipe();
}

//+------------------------------------------------------------------+
//| HEARTBEAT (file hb.txt) — Python → EA                            |
//|   Format: "HBHBT|<uptime_ms>|<status 0..4>|<model_ver>"          |
//|   Domain waktu = uptime mesin (GetTickCount64) — sama di EA &    |
//|   Python (PC yang sama) → umur HB valid walau Python restart.    |
//+------------------------------------------------------------------+
bool ExtReadHeartbeat()
{
   g_hbCacheValid = false;
   if(!FileIsExist(InpBrainHBFile)) return false;
   int h = FileOpen(InpBrainHBFile, FILE_READ | FILE_TXT | FILE_ANSI |
                    FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(h == INVALID_HANDLE) return false;
   string content = "";
   while(!FileIsEnding(h))
      content += FileReadString(h) + "\n";
   FileClose(h);
   string lines[];
   int n = StringSplit(content, '\n', lines);
   for(int i = 0; i < n; i++)
   {
      string parts[];
      if(StringSplit(lines[i], '|', parts) < 4) continue;
      if(parts[0] != EXT_HB_TAG) continue;
      g_hbLastUptimeMs = (ulong)StringToInteger(parts[1]);
      g_hbStatus       = (int)StringToInteger(parts[2]);
      g_hbModelVer     = (int)StringToInteger(parts[3]);
      g_hbCacheValid   = true;
      return true;
   }
   return false;
}

//--- throttle baca file 1 dtk (dipanggil tiap tick + OnTimer)
void ExtRefreshHeartbeat()
{
   if(!g_extActive) return;
   ulong nowMs = GetTickCount64();
   if(g_lastHBReadMs != 0 && (nowMs - g_lastHBReadMs) < 1000) return;
   g_lastHBReadMs = nowMs;
   ExtReadHeartbeat();
}

//+------------------------------------------------------------------+
//| EXT: EMERGENCY (B3) — close kaki lokal per InpBrainEmergencyMode |
//|   DATA_LOCAL → kedua kaki; DATA_PIPE → kaki milik terminal ini   |
//|   (peer EA menjalankan aturan sama utk kaki-nya → total tertutup)|
//+------------------------------------------------------------------+
void ExtEmergencyAction()
{
   if(InpBrainEmergencyMode == EMERGENCY_NO_NEW)
   {
      PrintFormat("🚨 [EXT] EMERGENCY: NO_NEW — posisi ditahan, fail-safe tetap jalan");
      return;
   }
   CaptureClosedPnL();
   bool cM = true, cO = true;
   if(InpDataSource == DATA_LOCAL)
   {
      cM = CloseMagicPositions(g_mainSym);
      cO = CloseMagicPositions(g_overlaySym);
   }
   else if(g_isMaster)
      cM = CloseMagicPositions(g_mainSym);
   else
      cO = CloseMagicPositions(g_overlaySym);
   g_inSellPos = false;
   g_inBuyPos  = false;
   SaveState();
   PrintFormat("🚨 [EXT] EMERGENCY CLOSE ALL | main=%s overlay=%s",
               (cM ? "OK" : "FAIL"), (cO ? "OK" : "FAIL"));
}

//+------------------------------------------------------------------+
//| EXT: transisi mode (degradasi langsung, pemulihan butuh streak)  |
//+------------------------------------------------------------------+
void ApplyBrainMode(ENUM_BRAIN_MODE m)
{
   if(m == g_brainMode) return;
   ENUM_BRAIN_MODE old = g_brainMode;
   g_brainMode = m;
   if(m == BM_FRESH)
   {
      g_hbEverFresh = true;
      PrintFormat("🧠 [EXT] mode brain: %s → FRESH | hbStatus=%d model=%d",
                  BrainModeName(old), g_hbStatus, g_hbModelVer);
      if(old == BM_EMERGENCY)
         PrintFormat("✅ Brain restored | mode=FRESH (menunggu perintah brain)");
   }
   else if(m == BM_STALE)
   {
      g_extFreshStreakMs = 0;
      PrintFormat("⚠️ [EXT] mode brain: %s → STALE | no-new-trades%s",
                  BrainModeName(old),
                  (InpBrainFailoverExits ? " + failover exit lokal" : " (hanya z-stop)"));
   }
   else if(m == BM_EMERGENCY)
   {
      PrintFormat("🚨 [EXT] mode brain: %s → EMERGENCY | umur HB >= %ds",
                  BrainModeName(old), InpBrainHBEmergencySec);
      ExtEmergencyAction();
   }
}

//+------------------------------------------------------------------+
//| EXT: behavior matrix B1-B3 (dipanggil tiap tick + OnTimer)       |
//|   B1 FRESH     : HB < NoTradeSec DAN pipe EXT connected          |
//|   B2 STALE     : NoTradeSec <= HB < EmergencySec (atau pipe putus)|
//|   B3 EMERGENCY : HB >= EmergencySec (atau file hilang usai FRESH)|
//|   Pemulihan mode hanya lewat streak FRESH 10 dtk (anti flap).    |
//+------------------------------------------------------------------+
void ExtHeartbeatCheck()
{
   if(!g_extActive) return;
   bool pipeOk = (g_extSrvHandle != INVALID_HANDLE_VALUE && g_extConnected);
   ulong nowMs = GetTickCount64();

   ENUM_BRAIN_MODE candidate;
   if(g_hbCacheValid)
   {
      ulong ageMs = (nowMs >= g_hbLastUptimeMs) ? (nowMs - g_hbLastUptimeMs) : 0;
      if(ageMs < (ulong)InpBrainHBNoTradeSec * 1000 && pipeOk)
         candidate = BM_FRESH;
      else if(ageMs < (ulong)InpBrainHBEmergencySec * 1000)
         candidate = BM_STALE;
      else
         candidate = BM_EMERGENCY;
   }
   else
      candidate = g_hbEverFresh ? BM_EMERGENCY : BM_STALE;

   //--- degradasi langsung
   if(candidate > g_brainMode)
   {
      ApplyBrainMode(candidate);
      g_extFreshStreakMs = 0;
   }
   else if(candidate < g_brainMode)
   {
      //--- pemulihan: hanya turun ke FRESH setelah streak stabil (anti flap)
      if(candidate == BM_FRESH)
      {
         ulong dtMs = (g_extLastCheckMs != 0 && nowMs > g_extLastCheckMs) ? (nowMs - g_extLastCheckMs) : 0;
         g_extFreshStreakMs += dtMs;
         if(g_extFreshStreakMs >= EXT_FRESH_STREAK_MS)
         {
            ApplyBrainMode(BM_FRESH);
            g_extFreshStreakMs = 0;
         }
      }
      //--- candidate STALE saat EMERGENCY → tahan; pulihkan hanya lewat streak FRESH
   }
   g_extLastCheckMs = nowMs;

   //--- EMERGENCY CLOSE_ALL: retry close kaki lokal tiap REPAIR_RETRY_MS
   //    selama masih ada posisi (close pertama bisa gagal — market closed dll)
   if(g_brainMode == BM_EMERGENCY && InpBrainEmergencyMode == EMERGENCY_CLOSE_ALL)
   {
      if(g_lastEmergencyRetryMs == 0 || (nowMs - g_lastEmergencyRetryMs) >= REPAIR_RETRY_MS)
      {
         bool hasMain = HasMagicPosition(g_mainSym);
         bool hasOver = false;
         if(InpDataSource == DATA_LOCAL || !g_isMaster)
            hasOver = HasMagicPosition(g_overlaySym);
         if(hasMain || hasOver)
         {
            g_lastEmergencyRetryMs = nowMs;
            PrintFormat("🚨 [EXT] EMERGENCY retry close (main=%s overlay=%s)",
                        (hasMain ? "Y" : "N"), (hasOver ? "Y" : "N"));
            ExtEmergencyAction();
         }
      }
   }
}

//+------------------------------------------------------------------+
//| EXT fail-safe per CLOSED BAR (dipanggil dari OnTick):            |
//|   B1 FRESH  : hanya P1 z-stop (cross-MA exit = otoritas brain)   |
//|   B2 STALE  : z-stop + (bila InpBrainFailoverExits) cross-MA exit|
//|   B3 EMERGENCY: posisi di-clear (tidak ada yg di-exit)           |
//+------------------------------------------------------------------+
void ExtFailSafeTick()
{
   if(!g_extActive) return;

   //--- B2 failover: exit lokal penuh (cross-MA) saat brain stale
   if(g_brainMode == BM_STALE && InpBrainFailoverExits)
   {
      if(g_inSellPos)
      {
         bool crossUpMA = (g_basisPrev < g_maPrev) && (g_basisT >= g_maT);
         if(crossUpMA)
         {
            PrintFormat("⚠️ [EXT failover] EXIT SELL lokal (cross-MA) — brain stale");
            uint rs = EXT_REASON_NONE;
            ExtExecuteClose(true, rs);
         }
      }
      else if(g_inBuyPos)
      {
         bool crossDownMA = (g_basisPrev > g_maPrev) && (g_basisT <= g_maT);
         if(crossDownMA)
         {
            PrintFormat("⚠️ [EXT failover] EXIT BUY lokal (cross-MA) — brain stale");
            uint rs = EXT_REASON_NONE;
            ExtExecuteClose(false, rs);
         }
      }
   }

   //--- P1 z-stop: hard fail-safe (semua mode EXT), aktif setelah InpZScoreMinBars
   if(InpZScoreStopLoss > 0.0 && g_barsElapsed >= InpZScoreMinBars &&
      (g_inSellPos || g_inBuyPos))
   {
      double z = CalcZScore();
      g_zscoreLast = z;
      if(g_inSellPos && z > InpZScoreStopLoss)
      {
         PrintFormat("🛑 [EXT] Z-STOP SELL exit | z=%.2f > %.2f | basis=%.5f MA=%.5f",
                     z, InpZScoreStopLoss, g_basisT, g_maT);
         uint rs = EXT_REASON_NONE;
         ExtExecuteClose(true, rs);
         g_armedSellExpired = true;   // anti re-entry arah sama sampai basis pulih
      }
      else if(g_inBuyPos && z < -InpZScoreStopLoss)
      {
         PrintFormat("🛑 [EXT] Z-STOP BUY exit | z=%.2f < -%.2f | basis=%.5f MA=%.5f",
                     z, InpZScoreStopLoss, g_basisT, g_maT);
         uint rs = EXT_REASON_NONE;
         ExtExecuteClose(false, rs);
         g_armedBuyExpired = true;
      }
   }
}

//+------------------------------------------------------------------+
//| EXT: tulis state.csv (EA → Python, tiap InpBrainStateWriteSec)   |
//|   ts_ms = uptime EA (domain sama dgn brain di PC yg sama).       |
//|   Kontrak brain: baris stale > 5s → anggap EA mati/berhenti.     |
//|   Anti unbounded growth: > EXT_STATE_MAX_BYTES → truncate+header.|
//+------------------------------------------------------------------+
void ExtWriteStateCSV()
{
   if(!g_extActive || g_extStateFile == "") return;
   ulong nowMs = GetTickCount64();
   if(g_extLastStateWriteMs != 0 && (nowMs - g_extLastStateWriteMs) < (ulong)(InpBrainStateWriteSec * 1000))
      return;
   g_extLastStateWriteMs = nowMs;

   //--- P/L mengambang kaki lokal (posisi magic milik EA ini)
   double pnlOpen = 0.0;
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      if(sym != g_mainSym && sym != g_overlaySym) continue;
      pnlOpen += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
   }

   int h = FileOpen(g_extStateFile, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI |
                    FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   if(FileSize(h) > EXT_STATE_MAX_BYTES)
   {
      //--- truncate + header baru (brain lama tidak jalan berminggu-minggu)
      FileClose(h);
      h = FileOpen(g_extStateFile, FILE_WRITE | FILE_TXT | FILE_ANSI |
                   FILE_SHARE_READ | FILE_SHARE_WRITE);
      if(h == INVALID_HANDLE) return;
      FileWriteString(h, "ts_ms,in_sell,in_buy,equity,pnl_open,cooldown_left,zscore_last,mode,magic,last_ack_seq\n");
   }
   else if(FileTell(h) == 0)
      FileWriteString(h, "ts_ms,in_sell,in_buy,equity,pnl_open,cooldown_left,zscore_last,mode,magic,last_ack_seq\n");

   FileWriteString(h, StringFormat("%I64u,%d,%d,%.2f,%.2f,%d,%.3f,%u,%I64d,%I64u\n",
                   nowMs, (g_inSellPos ? 1 : 0), (g_inBuyPos ? 1 : 0),
                   AccountInfoDouble(ACCOUNT_EQUITY), pnlOpen,
                   g_cooldownLeft, g_zscoreLast, (uint)g_brainMode, g_magic, g_extLastAckSeq));
   FileClose(h);
}

//+------------------------------------------------------------------+
//| EXPIRATION CHECK — panggil di awal OnInit()                      |
//+------------------------------------------------------------------+
bool CheckExpiration()
{
   datetime expiredTime = StringToTime(EXPIRED_DATE_STRING);
   if(expiredTime == 0) return true;
   datetime nowTime = TimeCurrent();
   if(nowTime > expiredTime) return false;
   return true;
}

//+------------------------------------------------------------------+
//| v1.30 Opsi A: cari handle IND yang sudah terpasang di chart.       |
//|   IND set short name "HybridBasis(LOCAL|PIPE)" (Ind.mq5 L2452).     |
//|   Karena indicator_separate_window, IND ada di sub-window ≥ 1,    |
//|   tapi kita iterasi SEMUA window (main + sub) untuk robust.        |
//|   Return handle bila ketemu, INVALID_HANDLE bila tidak.            |
//+------------------------------------------------------------------+
long FindChartIndicatorHandle(string prefix)
{
   long chart = 0;  // chart saat ini
   int totalWin = (int)ChartGetInteger(chart, CHART_WINDOWS_TOTAL);
   for(int win = 0; win < totalWin; win++)
   {
      int totalInd = (int)ChartIndicatorsTotal(chart, win);
      for(int i = 0; i < totalInd; i++)
      {
         string nm = ChartIndicatorName(chart, win, i);
         if(StringFind(nm, prefix) == 0)
            return (long)ChartIndicatorGet(chart, win, nm);  // v1.33: 3rd param = shortname (string), bukan index int → fix implicit number→string warning
      }
   }
   return INVALID_HANDLE;
}

//+------------------------------------------------------------------+
//| v1.30 Opsi A: cetak checklist config IND yang EA harapkan.        |
//|   User harus pasang IND chart dgn config konsisten supaya basis   |
//|   yang EA baca == basis yang user lihat.                          |
//+------------------------------------------------------------------+
void PrintIndConfigChecklist()
{
   PrintFormat("📋 Checklist IND chart (harus konsisten dgn EA):");
   PrintFormat("   DataSource=%s | MySide=%s | SyncKey=%s",
               (InpDataSource == DATA_LOCAL ? "DATA_LOCAL" : "DATA_PIPE"),
               (InpMySide == SIDE_MAIN ? "MAIN" : "OVERLAY"),
               InpSyncKey);
   PrintFormat("   MainSymbol=%s | OverlaySymbol=%s | PriceMode=%d (gate arah EA)",
               (InpMainSymbol == "" ? _Symbol : InpMainSymbol),
               (InpOverlaySymbol == "" ? "(auto)" : InpOverlaySymbol),
               (int)InpPriceMode);
   PrintFormat("   Band/MAPeriod/Quantile config → bebas di IND (EA baca via buffer)");
}

//+------------------------------------------------------------------+
//| ONINIT                                                           |
//+------------------------------------------------------------------+
int OnInit()
{
   //--- EXPIRATION CHECK — tolak init bila program sudah expired
   if(!CheckExpiration())
      return INIT_FAILED;

   //--- P3 v1.27: validasi input EA-only (pre-iCustom, pesan spesifik)
   if(InpLotSize <= 0.0)
   {
      PrintFormat("❌ InpLotSize harus > 0 (sekarang %.2f)", InpLotSize);
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpLegTimeoutMs < 100)
   {
      PrintFormat("❌ InpLegTimeoutMs harus >= 100 ms (sekarang %d) — 0 = instant timeout, semua OPEN/CLOSE gagal", InpLegTimeoutMs);
      return INIT_PARAMETERS_INCORRECT;
   }
   if(InpAggRefreshSec < 1)
   {
      PrintFormat("⚠️ InpAggRefreshSec < 1 (sekarang %d) — clamp ke 1 (anti heavy I/O tiap tick)", InpAggRefreshSec);
      // clamp di sini, input asli tidak diubah
   }
   if(InpHedgeMode == HEDGE_FIXED && InpFixedRatio <= 0.0)
   {
      PrintFormat("❌ InpFixedRatio harus > 0 saat HEDGE_FIXED (sekarang %.4f) — 0 = lotOver=0, EA silent no-trade", InpFixedRatio);
      return INIT_PARAMETERS_INCORRECT;
   }

   //--- isolasi DATA_PIPE dari Strategy Tester
   if(InpDataSource == DATA_PIPE && MQLInfoInteger(MQL_TESTER))
   {
      PrintFormat("❌ DATA_PIPE tidak didukung di Strategy Tester");
      return INIT_FAILED;
   }

   //--- v1.38: validasi EXTERNAL BRAIN (sebelum init resource apa pun)
   g_extActive = InpUseExternalBrain;
   if(g_extActive)
   {
      if(MQLInfoInteger(MQL_TESTER))
      {
         PrintFormat("❌ EXTERNAL BRAIN butuh Python live — tidak didukung di Strategy Tester");
         return INIT_FAILED;
      }
      if(InpShadowMode)
      {
         PrintFormat("❌ EXTERNAL BRAIN + ShadowMode tak didukung fase 1 (paper trade di backtest Python)");
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBrainHBNoTradeSec < 2)
      {
         PrintFormat("❌ InpBrainHBNoTradeSec >= 2 (sekarang %d)", InpBrainHBNoTradeSec);
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBrainHBEmergencySec <= InpBrainHBNoTradeSec)
      {
         PrintFormat("❌ InpBrainHBEmergencySec (%d) harus > InpBrainHBNoTradeSec (%d)",
                     InpBrainHBEmergencySec, InpBrainHBNoTradeSec);
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBrainPumpMs < 50)
      {
         PrintFormat("❌ InpBrainPumpMs >= 50 (sekarang %d)", InpBrainPumpMs);
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBrainStateWriteSec < 1)
      {
         PrintFormat("❌ InpBrainStateWriteSec >= 1 (sekarang %d)", InpBrainStateWriteSec);
         return INIT_PARAMETERS_INCORRECT;
      }
      if(InpBrainMaxLotMain < 0.0)
         PrintFormat("⚠️ InpBrainMaxLotMain < 0 → diabaikan (cap harus >= 0)");
   }

   //--- identitas bridge (master/slave)
   g_isMaster  = (InpMySide == SIDE_MAIN);
   g_bridgeKey = InpSyncKey;
   if(g_bridgeKey == "") g_bridgeKey = "HybridBasis";
   if(g_isMaster) g_masterSessionId = GetTickCount64();

   PrintFormat("ℹ Mode: %s | DataSource=%s | SyncKey=%s",
               (g_isMaster ? "MASTER" : "SLAVE"),
               (InpDataSource == DATA_LOCAL ? "DATA_LOCAL" : "DATA_PIPE"),
               g_bridgeKey);

   //--- resolve simbol role-aware
   if(InpDataSource == DATA_LOCAL)
   {
      g_mainSym    = (InpMainSymbol == "") ? _Symbol : InpMainSymbol;
      g_overlaySym = InpOverlaySymbol;
      if(g_overlaySym == "")
      {
         PrintFormat("❌ DATA_LOCAL: InpOverlaySymbol wajib diisi");
         return INIT_PARAMETERS_INCORRECT;
      }
   }
   else
   {
      if(g_isMaster)
      {
         g_mainSym    = (InpMainSymbol == "") ? _Symbol : InpMainSymbol;
         g_overlaySym = InpOverlaySymbol;
      }
      else
      {
         g_overlaySym = (InpOverlaySymbol == "") ? _Symbol : InpOverlaySymbol;
         g_mainSym    = InpMainSymbol;
      }
   }

   //--- v1.31 FIX: sanity-check role vs chart symbol. EA MASTER mengeksekusi kaki
   //    MAIN broker di chart tempat ia attach → chart _Symbol HARUS = g_mainSym.
   //    Bila user attach EA MASTER di chart OVERLAY (lupa ganti InpMySide ke
   //    SIDE_OVERLAY/SLAVE), _Symbol ≠ g_mainSym → eksekusi salah kaki. Deteksi:
   //    bila InpMainSymbol eksplisit ≠ _Symbol saat MASTER, atau InpOverlaySymbol
   //    eksplisit ≠ _Symbol saat SLAVE → warning. (Bila input kosong, _Symbol
   //    dipakai sebagai default → tak bisa deteksi, beri reminder saja.)
   if(g_isMaster && InpMainSymbol != "" && InpMainSymbol != _Symbol)
      PrintFormat("⚠️ Konfig salah: EA MASTER attach di chart %s, tapi InpMainSymbol=%s. "
                  "MASTER mengeksekusi kaki MAIN di chart ini → chart HARUS = symbol MAIN. "
                  "Bila chart %s adalah OVERLAY, ubah InpMySide=SIDE_OVERLAY (SLAVE).",
                  _Symbol, InpMainSymbol, _Symbol);
   else if(g_isMaster && InpMainSymbol == "")
      PrintFormat("ℹ️ Reminder: EA MASTER attach di chart %s (dipakai sebagai MAIN). "
                  "Pastikan chart ini benar = symbol MAIN broker, BUKAN overlay. "
                  "Bila ini chart overlay → ubah InpMySide=SIDE_OVERLAY (SLAVE).", _Symbol);
   else if(!g_isMaster && InpOverlaySymbol != "" && InpOverlaySymbol != _Symbol)
      PrintFormat("⚠️ Konfig salah: EA SLAVE attach di chart %s, tapi InpOverlaySymbol=%s. "
                  "SLAVE mengeksekusi kaki OVERLAY di chart ini → chart HARUS = symbol OVERLAY. "
                  "Bila chart %s adalah MAIN, ubah InpMySide=SIDE_MAIN (MASTER).",
                  _Symbol, InpOverlaySymbol, _Symbol);
   else if(!g_isMaster && InpOverlaySymbol == "")
      PrintFormat("ℹ️ Reminder: EA SLAVE attach di chart %s (dipakai sebagai OVERLAY). "
                  "Pastikan chart ini benar = symbol OVERLAY broker, BUKAN main.", _Symbol);

   if(g_mainSym != "" && g_overlaySym != "" && g_mainSym == g_overlaySym)
   {
      PrintFormat("❌ Main & Overlay tidak boleh sama");
      return INIT_PARAMETERS_INCORRECT;
   }

   //--- SymbolSelect conditional by role
   if(InpDataSource == DATA_LOCAL)
   {
      if(!SymbolSelect(g_mainSym, true) || !SymbolSelect(g_overlaySym, true))
      {
         PrintFormat("❌ Gagal SymbolSelect | Main=%s | Overlay=%s",
                     g_mainSym, g_overlaySym);
         return INIT_FAILED;
      }
   }
   else if(g_isMaster)
   {
      if(!SymbolSelect(g_mainSym, true))
      {
         PrintFormat("❌ [Master] Gagal SymbolSelect Main=%s", g_mainSym);
         return INIT_FAILED;
      }
   }
   else
   {
      if(!SymbolSelect(g_overlaySym, true))
      {
         PrintFormat("❌ [Slave] Gagal SymbolSelect Overlay=%s", g_overlaySym);
         return INIT_FAILED;
      }
   }

   //--- digits & symbol info
   g_mainDigits    = (g_mainSym    != "") ? (int)SymbolInfoInteger(g_mainSym,    SYMBOL_DIGITS) : 0;
   g_overlayDigits = (g_overlaySym != "") ? (int)SymbolInfoInteger(g_overlaySym, SYMBOL_DIGITS) : 0;

   bool mainBound = symMain.Name(g_mainSym);
   bool overBound = symOverlay.Name(g_overlaySym);
   if(InpDataSource == DATA_LOCAL && (!mainBound || !overBound))
   {
      PrintFormat("❌ Gagal CSymbolInfo.Name");
      return INIT_FAILED;
   }
   if(mainBound) symMain.RefreshRates();
   if(overBound) symOverlay.RefreshRates();

   g_tickValueMain    = SymbolInfoDouble(g_mainSym,    SYMBOL_TRADE_TICK_VALUE);
   g_tickSizeMain     = SymbolInfoDouble(g_mainSym,    SYMBOL_TRADE_TICK_SIZE);
   g_contractSizeMain = SymbolInfoDouble(g_mainSym,    SYMBOL_TRADE_CONTRACT_SIZE);
   g_tickValueOver    = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_VALUE);
   g_tickSizeOver     = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_TICK_SIZE);
   g_contractSizeOver = SymbolInfoDouble(g_overlaySym, SYMBOL_TRADE_CONTRACT_SIZE);
   if(g_tickSizeMain  <= 0) g_tickSizeMain  = 1.0;
   if(g_tickSizeOver  <= 0) g_tickSizeOver  = 1.0;

   //--- hedge ratio
   if(InpDataSource == DATA_PIPE && !g_isMaster)
   {
      g_hedgeRatio = 1.0;
   }
   else if(InpHedgeMode == HEDGE_CONTRACT_VALUE)
   {
      if(InpDataSource == DATA_PIPE && g_isMaster)
      {
         g_hedgeRatio = 1.0;
      }
      else
      {
         double vpuMain = g_tickValueMain / g_tickSizeMain;
         double vpuOver = g_tickValueOver / g_tickSizeOver;
         if(vpuOver <= 0.0)
         {
            PrintFormat("❌ HEDGE_CONTRACT_VALUE: vpuOverlay=0");
            return INIT_PARAMETERS_INCORRECT;
         }
         g_hedgeRatio = vpuMain / vpuOver;
      }
   }
   else if(InpHedgeMode == HEDGE_DYNAMIC)
   {
      double vpuMain = g_tickValueMain / g_tickSizeMain;
      double vpuOver = (g_tickValueOver > 0) ? (g_tickValueOver / g_tickSizeOver) : 1.0;
      g_hedgeRatio = (vpuOver > 0) ? (vpuMain / vpuOver) : 1.0;
   }
   else if(InpHedgeMode == HEDGE_OLS_PRICE)
   {
      //--- init: ambil kontrak-value sebagai seed; UpdateOLSHedgeRatio isi β live
      if(InpDataSource == DATA_PIPE && g_isMaster)
         g_hedgeRatio = 1.0;  // akan di-update oleh UpdateOLSHedgeRatio (fallback CV)
      else
      {
         double vpuMain = g_tickValueMain / g_tickSizeMain;
         double vpuOver = (g_tickValueOver > 0) ? (g_tickValueOver / g_tickSizeOver) : 1.0;
         g_hedgeRatio = (vpuOver > 0) ? (vpuMain / vpuOver) : 1.0;
      }
      g_olsBeta  = 1.0;
      g_olsValid = false;
   }
   else
   {
      g_hedgeRatio = InpFixedRatio;
   }

   //--- magic number: UNIK PER CHART (fix tabrakan multi-instance).
   //    Input hash = ChartID — ID chart unik dan stabil di profil terminal.
   //    JANGAN pakai simbol+TF: semua instance USOIL,M5 menghasilkan string
   //    identik → magic identik → keempat EA saling menganggap posisi
   //    instance lain miliknya (close/exit silang antar chart).
   //
   //    v1.34 PRECISION FIX: mask & ((1<<52)-1) — bukan (1<<63)-1.
   //    Alasan: EA publish magic ke GlobalVariable (tipe double, mantissa 53-bit,
   //    presisi penuh hanya s/d 2^52 ≈ 4.5e15, ~16 digit). Mask 63-bit (max 2^63-1
   //    ≈ 9.2e18, ~19 digit) overflow double → precision loss → angka dibulatkan
   //    oleh sistem → IND auto-discover cari GV dgn magic bulat (beda dgn asli)
   //    → "GV shadow belum tersedia" walau EA aktif.
   //    Mask 52-bit: magic ≤ 4.5e15 (16 digit) → muat presisi penuh di double →
   //    IND baca magic marker GV = magic EA persis → auto-discover sukses.
   //    Trade-off: 2^52 ruang magic (~4.5e15 nilai) vs 2^63 (~9.2e18). Untuk
   //    chart-id hash collision: tetap sangat besar, collision praktis nol.
   if(InpMagicOverride != 0)
   {
      g_magic = InpMagicOverride;
      //--- v1.36: bila user override >= 2^52 DAN ShadowMode aktif → FAIL EARLY.
      //    Sebelumnya hanya Print warning, tapi EA tetap berjalan dengan magic
      //    yang tidak bisa di-discover oleh IND (precision loss di GlobalVariable
      //    tipe double). Hasilnya: IND selalu tampilkan "GV shadow belum tersedia"
      //    → user keliru anggap EA mati. Fail early (INIT_PARAMETERS_INCORRECT)
      //    jauh lebih aman: user langsung sadar dan perbaiki input.
      //    Alasan: double IEEE 754 mantissa 53-bit, presisi penuh hanya s/d 2^52.
      if(InpShadowMode && (ulong)g_magic >= ((ulong)1 << 52))
      {
         PrintFormat("❌ Magic override=%I64d >= 2^52 (4503599627370496) tidak aman untuk ShadowMode. "
                     "GlobalVariable (double) kehilangan presisi → IND auto-discover gagal. "
                     "Gunakan magic < 2^52 atau nonaktifkan InpShadowMode.", g_magic);
         return INIT_PARAMETERS_INCORRECT;
      }
   }
   else
   {
      string chartId = "HybridBasis_EA|chart=" + IntegerToString((long)ChartID());
      g_magic = (long)(HashStringDJB2(chartId) & (((ulong)1 << 52) - 1));  // v1.34: 52-bit (presisi double penuh)
   }
   g_stateFile = StringFormat("HBState_%I64d.state", g_magic);
   PrintFormat("ℹ️ [Magic] ChartID=%I64d | Override=%I64d | Magic=%I64d | StateFile=%s",
               (long)ChartID(), InpMagicOverride, g_magic, g_stateFile);

   //--- P3: Shadow file init
   if(InpShadowMode)
   {
      if(InpShadowLogFile != "")
         g_shadowFile = InpShadowLogFile;
      else
         g_shadowFile = StringFormat("HB_Shadow_%I64d.csv", g_magic);
      if(InpShadowResetCSV)
      {
         int flags = FILE_WRITE | FILE_CSV | FILE_ANSI;
         if(InpAggUseCommonFolder) flags |= FILE_COMMON;
         int h = FileOpen(g_shadowFile, flags, ',');
         if(h != INVALID_HANDLE) FileClose(h);
         g_shadowHeaderWritten = false;
      }
      PrintFormat("🎭 SHADOW MODE aktif | file=%s | resetCSV+eqPeak=%s",
                  g_shadowFile, (InpShadowResetCSV ? "Y" : "N"));
      if(InpShadowResetCSV) g_equityPeak = AccountInfoDouble(ACCOUNT_EQUITY);
   }
   else
   {
      g_shadowFile = "";
   }
   //--- P3 v1.27: Shadow state file path + initial mirror flag
   if(InpShadowMode)
   {
      if(InpShadowStateFile != "")
         g_shadowStateFile = InpShadowStateFile;
      else
         g_shadowStateFile = StringFormat("HB_Shadow_%I64d.state", g_magic);
      g_shadowMirror = InpShadowMirror;
      PrintFormat("🎭 SHADOW v1.29 | stateFile=%s | persist=%s | refreshTick=%d | mirror(input)=%s",
                  g_shadowStateFile, (InpShadowPersistState ? "Y" : "N"),
                  InpShadowRefreshTick, (InpShadowMirror ? "Y" : "N"));
      //--- v1.27: DATA_PIPE + Mirror — slave leg (Overlay) tidak di-maintain di shadow
      //    mode (pipe housekeeping di-skip di OnTick). Mirror hanya berlaku untuk
      //    kaki Main lokal; slave Overlay tetap virtual. Log warning supaya operator sadar.
      if(InpShadowMirror && InpDataSource == DATA_PIPE && g_isMaster)
      {
         PrintFormat("⚠️ SHADOW Mirror + DATA_PIPE: slave Overlay leg TIDAK ter-mirror (pipe housekeeping di-skip di shadow). Hanya Main broker lokal yang dieksekusi real.");
      }
   }
   if(g_equityPeak <= 0.0) g_equityPeak = AccountInfoDouble(ACCOUNT_EQUITY);

   //--- P4: aggregate risk heartbeat file
   g_aggSelfFile = StringFormat("HB_Agg_%I64d.agg", g_magic);
   if(InpMaxAggLotsMain > 0.0 || InpMaxAggNotionalUSD > 0.0 || InpDDBrakePct > 0.0)
      PrintFormat("📊 AGG-RISK aktif | self=%s | common=%s | maxLots=%.2f maxNotional=%.2f DDBrake=%.2f%%",
                  g_aggSelfFile, (InpAggUseCommonFolder ? "Y" : "N"),
                  InpMaxAggLotsMain, InpMaxAggNotionalUSD, InpDDBrakePct);

   //--- CTrade config
   trade.SetExpertMagicNumber(g_magic);
   trade.SetDeviationInPoints(InpSlippage);
   string localSym = g_isMaster ? g_mainSym : g_overlaySym;
   trade.SetTypeFilling(GetSupportedFilling(localSym));

   //--- clamp cooldown
   if(InpCooldownBars < 0)
   {
      g_cooldownBars = 0;
      PrintFormat("⚠️ InpCooldownBars=%d < 0 → clamp ke 0", InpCooldownBars);
   }
   else
      g_cooldownBars = InpCooldownBars;

   //--- P5 v1.29: clamp input filter sinyal (anti negatif / nilai tak masuk akal)
   if(InpLossCooldownMult < 0.0)
      PrintFormat("⚠️ InpLossCooldownMult=%.2f < 0 → diabaikan (mult harus >= 0)", InpLossCooldownMult);
   if(InpMaxSpreadPts < 0)
      PrintFormat("⚠️ InpMaxSpreadPts=%d < 0 → diabaikan (spread gate harus >= 0)", InpMaxSpreadPts);
   if(InpMinTickVolume < 0)
      PrintFormat("⚠️ InpMinTickVolume=%I64d < 0 → diabaikan (vol gate harus >= 0)", InpMinTickVolume);

   //+----------------------------------------------------------------+
   //| v1.30 Opsi A: REUSE IND chart (single source of truth)         |
   //|                                                                |
   //|   EA cari handle IND yang sudah user pasang di chart berdasar  |
   //|   short-name prefix "HybridBasis(". Bila ketemu → CopyBuffer    |
   //|   dari handle itu (1 instance, nol pipe collision, visual =   |
   //|   eksekusi). Bila tak ketemu → fallback iCustom (spawn IND      |
   //|   default-config) supaya EA tetap jalan.                       |
   //+----------------------------------------------------------------+
   g_indiOwned = false;
   //--- v1.35: bypass cari visual IND di Strategy Tester (chart tester terisolasi,
   //    tak load IND visual user → FindChartIndicatorHandle selalu INVALID_HANDLE).
   //    Safety belt: langsung ke fallback iCustom supaya input backtest EA dipakai.
   bool inTester = (bool)MQLInfoInteger(MQL_TESTER);
   if(!inTester)
      g_indiHandle = (int)FindChartIndicatorHandle("HybridBasis(");
   else
      g_indiHandle = INVALID_HANDLE;  // tester: skip, pakai fallback iCustom

   if(g_indiHandle != INVALID_HANDLE && g_indiHandle != 0)
   {
      PrintFormat("✅ Reuse IND chart | handle=%d | single instance (visual=eksekusi)", g_indiHandle);
      PrintIndConfigChecklist();
   }
   else
   {
      //--- Fallback: IND chart belum dipasang (atau belum selesai loading saat EA
      //    di-init, ATAU Strategy Tester) → spawn via iCustom.
      //
      //    v1.35: Input analitik (band/quantile/adaptive/MA/usePct/minValid) PAKAI
      //    INPUT EA group "PARAMETER INDIKATOR (KHUSUS BACKTEST)" — bukan literal.
      //    Memungkinkan batch optimization di tester (cari K/MAPeriod/BandMethod
      //    optimal tanpa edit kode). Di Live dgn IND visual: input ini diabaikan
      //    (single source of truth = IND chart). 61 argumen tetap align dgn IND.
      //
      //    v1.31 FIX: SyncKey fallback pakai suffix "_EA" supaya pipe name-nya
      //    BERBEDA dari visual IND chart (MQL5_HybridBasis_<key>_M vs ..._<key>_EA_M).
      //    Tanpa suffix, kedua instance (visual + iCustom) berebut pipe sama →
      //    PIPE_BUSY 231 + PIPE_CLOSING 232 terus-menerus. Dgn suffix, fallback
      //    instance punya pipe sendiri (tidak collide). Visual IND tetap jadi
      //    single source of truth untuk tampilan; fallback hanya buffer output.
      //    Catatan: bila user LALAI pasang IND chart, fallback ini berjalan
      //    mandiri (tanpa pipe collision) — pipe fallback +EA hanya dipakai 1
      //    instance (iCustom), visual IND tidak ada. Aman.
      if(inTester)
         PrintFormat("ℹ️ Tester mode → fallback iCustom pakai INPUT BACKTEST EA | BandMethod=%d MAPeriod=%d K=%.2f Quantile=%.2f/%.2f",
                     InpBandMethod, InpMAPeriod, InpBandMultiplier, InpUpperQuantile, InpLowerQuantile);
      else
         PrintFormat("⚠️ IND chart tak ditemukan → fallback iCustom (input backtest EA, SyncKey=%s_EA)",
                     InpSyncKey);
      PrintIndConfigChecklist();
      g_indiOwned = true;
      g_indiHandle = iCustom(_Symbol, g_chartTF, INDI_NAME,
         //--- Group 1: SUMBER DATA (3 input)
         "",
         InpDataSource, InpMainSymbol, InpOverlaySymbol,
         //--- Group 2: KONEKSI 2 BROKER (6 input) — delay/tolerance = default IND (bukan input EA).
         //    SyncKey + suffix "_EA" (v1.31 fix pipe collision).
         "",
         InpSyncKey + "_EA", InpMySide, 5, 0, 3600, 0,
         //--- Group 3: PANEL & METRIK (10 input)
         //    v1.32 FIX: InpShowPanel=false di fallback → fallback IND tak render
         //    panel chart (hanya buffer output untuk EA). Panel visual ditampilkan
         //    oleh IND chart yang user pasang (single source tampilan). Tanpa fix
         //    ini, 2 instance IND (visual + fallback) render panel di koordinat
         //    sama di main window (win=0) → saling timpa.
         "",
         false, PANEL_MAIN, 12, 15, 80,
         clrLimeGreen, clrRed, clrYellow, clrDodgerBlue, clrMagenta,
         //--- Group 4: RENDER GRAFIK BASIS (4 input)
         "",
         RENDER_PLOT, 2, 1, 900,
         //--- Group 5: PERHITUNGAN BASIS (4 input) — v1.35: pakai input backtest EA (bukan literal)
         "",
         InpPriceMode, InpUsePercentage, InpMAPeriod, InpMinValidSamples,
         //--- Group 6: METODE BAND (1 input) — v1.35: input backtest
         "",
         InpBandMethod,
         //--- Group 7: ASYMMETRIC BAND (1 input) — v1.35: input backtest
         "",
         InpBandMultiplier,
         //--- Group 8: ADAPTIVE BAND (6 input) — v1.35: input backtest
         "",
         InpAdaptiveBeta, InpAdaptiveKMin, InpAdaptiveKMax,
         InpVolFastPeriod, InpVolSlowPeriod, InpAdaptiveDir,
         //--- Group 9: QUANTILE BAND (3 input) — v1.35: input backtest
         "",
         InpQuantileWindow, InpUpperQuantile, InpLowerQuantile,
         //--- Group 10: HISTORY LOCAL (2 input) — default IND: fill=true bars=0
         "",
         true, 0,
         //--- Group 11: SINYAL MEAN REVERSION (7 input)
         "",
         InpEnableSignals, InpPipeWarmupBars, InpConfirmationBars,
         InpArmedExpiryBars, InpCooldownBars,
         true, false,   // InpLogSignals=true, InpShowSignalPanel=false
         //--- Group 12: SHADOW PANEL v2.10 (2 input) — auto-pass g_magic EA.
         //    v1.32 FIX: InpShowShadowPanel=false di fallback → fallback IND tak
         //    render shadow panel chart. Shadow panel ditampilkan oleh IND chart
         //    yang user pasang. Tanpa fix, 2 instance render shadow panel di
         //    koordinat sama → timpa.
         "",
         false, g_magic);

      if(g_indiHandle == INVALID_HANDLE)
      {
         PrintFormat("❌ Gagal iCustom(%s) | err=%d", INDI_NAME, GetLastError());
         return INIT_FAILED;
      }
   }

   ReconcilePositions();
   bool stateLoaded = LoadState();
   g_metrics.stateLoad = stateLoaded ? 1 : 0;
   g_metrics.stateLoadTs = GetTickCount64();

   //--- P3 v1.27: load shadow state if persistence enabled
   if(InpShadowMode && InpShadowPersistState)
      LoadShadowState();

   //--- init port-FSM
   g_effConfirmationBars = (InpConfirmationBars < 1) ? 1 : InpConfirmationBars;
   if(InpDataSource == DATA_LOCAL)
      g_barsElapsed = InpPipeWarmupBars + 1;
   else
      g_barsElapsed = 0;

   //--- pipe bridge init
   if(InpDataSource == DATA_PIPE)
   {
      string roleLetter = g_isMaster ? "M" : "O";
      string peerLetter = g_isMaster ? "O" : "M";
      g_srvPipeName = HB3_PIPE_PREFIX + g_bridgeKey + "_" + roleLetter;
      g_cliPipeName = HB3_PIPE_PREFIX + g_bridgeKey + "_" + peerLetter;
      ArrayResize(g_rxBuffer, 0);
      g_rxSize = 0;
      g_srvHandle = INVALID_HANDLE_VALUE; g_srvConnected = false;
      g_cliHandle = INVALID_HANDLE_VALUE;
      if(!CreateServerPipeCore(true))
         PrintFormat("⚠️ Pipe server belum jadi (retry tiap %d ms)", SRV_RECREATE_MS);
      if(!g_isMaster)
      {
         int pollMs = (int)MathMax(50, InpBridgePollMs);
         EventSetMillisecondTimer(pollMs);
      }
   }

   //--- v1.38: EXTERNAL BRAIN bridge init
   if(g_extActive)
   {
      g_extPumpMs    = (int)MathMax(50, InpBrainPumpMs);
      string brainKey = (InpBrainPipeKey != "") ? InpBrainPipeKey : g_bridgeKey;
      g_extPipeName  = HB3_PIPE_PREFIX + brainKey + "_" + (g_isMaster ? "M" : "O") + "_EXT";
      if(InpBrainStateFile != "")
         g_extStateFile = InpBrainStateFile;
      else
         g_extStateFile = StringFormat("HB_Bridge/state_%s.csv", (g_isMaster ? "M" : "O"));
      ArrayResize(g_extRxBuffer, 0);
      g_extRxSize      = 0;
      g_brainMode      = BM_STALE;   // awal: tanpa bukti HB fresh (pulihkan lewat streak 10 dtk)
      g_hbCacheValid   = false;
      g_hbEverFresh    = false;
      g_extNeedPing    = true;
      CreatePathDirs(InpBrainHBFile);
      CreatePathDirs(g_extStateFile);
      if(!CreateExtServerPipeCore(true))
         PrintFormat("⚠️ PIPE EXT belum jadi (retry tiap %d ms)", SRV_RECREATE_MS);
      EventSetMillisecondTimer(g_extPumpMs);
      PrintFormat("🧠 EXTERNAL BRAIN aktif | role=%s | pipe=%s | hb=%s | state=%s | noTrade=%ds emergency=%ds cross=%s",
                  (g_isMaster ? "MAIN" : "OVERLAY"), g_extPipeName, InpBrainHBFile, g_extStateFile,
                  InpBrainHBNoTradeSec, InpBrainHBEmergencySec,
                  (InpBrainCrossValidate ? "Y" : "N"));
      if(InpDataSource == DATA_PIPE && g_isMaster)
         PrintFormat("ℹ️ EXT + DATA_PIPE: pipe trade EA↔EA (HB3 v3) di-suppress — kaki Overlay dieksekusi EA terminal B atas perintah Brain B");
   }

   if(InpHedgeMode == HEDGE_DYNAMIC) UpdateDynamicHedgeRatio();
   else if(InpHedgeMode == HEDGE_OLS_PRICE) UpdateOLSHedgeRatio();

   PrintFormat("✅ HybridBasis_EA v1.38 OnInit | Main=%s | Overlay=%s | Magic=%I64d",
               g_mainSym, g_overlaySym, g_magic);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| ONDEINIT                                                         |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   SaveState();
   //--- P3 v1.27: persist shadow state before exit
   if(InpShadowMode && InpShadowPersistState)
      SaveShadowState();
   //--- P3 v1.27 fix: cleanup 10 GV shadow agar tidak stale di terminal storage
   //    (tanpa ini, _Mirror lama override input InpShadowMirror pada restart)
   if(InpShadowMode)
   {
      string gvBase = StringFormat("HB_Shadow_%I64d", g_magic);
      GlobalVariableDel(gvBase + "_Mirror");
      GlobalVariableDel(gvBase + "_PnL");
      GlobalVariableDel(gvBase + "_TradeId");
      GlobalVariableDel(gvBase + "_Wins");
      GlobalVariableDel(gvBase + "_Losses");
      GlobalVariableDel(gvBase + "_GrossProfit");
      GlobalVariableDel(gvBase + "_GrossLoss");
      GlobalVariableDel(gvBase + "_LastEntry");
      GlobalVariableDel(gvBase + "_LastExit");
      GlobalVariableDel(gvBase + "_InPos");
      //--- v1.33: hapus marker chart-id auto-discovery
      string gvMarker = StringFormat("HB_Shadow_EA_ChartID_%I64d", (long)ChartID());
      GlobalVariableDel(gvMarker);
   }
   //--- P3 v1.27 fix: hapus agg heartbeat file (anti akumulasi file stale)
   if(g_aggSelfFile != "")
   {
      int dflags = 0;
      if(InpAggUseCommonFolder) dflags = FILE_COMMON;
      FileDelete(g_aggSelfFile, dflags);
   }
   Comment("");
   //--- v1.30: hanya release handle iCustom (g_indiOwned). Handle dari ChartIndicatorGet
   //    adalah milik chart user — me-release-nya akan menghapus IND dari chart!
   if(g_indiHandle != INVALID_HANDLE && g_indiOwned)
   {
      IndicatorRelease(g_indiHandle);
   }
   g_indiHandle = INVALID_HANDLE;
   //--- v1.38: EXTERNAL BRAIN cleanup
   if(g_extActive)
   {
      EventKillTimer();
      ExtCloseServerPipe();
   }
   if(InpDataSource == DATA_PIPE)
   {
      if(!g_isMaster) EventKillTimer();
      CloseServerPipe();
      CloseClientHandle();
   }
}

//+------------------------------------------------------------------+
//| ONTIMER — slave poll perintah master via pipe                    |
//+------------------------------------------------------------------+
void OnTimer()
{
   //--- v1.38 EXT: pump + heartbeat + state.csv (master EXT kini punya timer;
   //    emergency & pemulihan mode tetap jalan walau tanpa tick)
   if(g_extActive)
   {
      ExtPump();
      ExtRefreshHeartbeat();
      ExtHeartbeatCheck();
      ExtWriteStateCSV();
   }
   if(InpDataSource != DATA_PIPE) return;
   if(g_isMaster) return;
   PipePollSlave();
}

//+------------------------------------------------------------------+
//| v1.31: coba switch dari fallback iCustom ke visual IND chart.    |
//|   Dipanggil dari OnTick tiap 60s bila g_indiOwned==true. Bila      |
//|   visual IND ketemu (selesai loading setelah EA init), release    |
//|   handle iCustom (tutup pipe fallback _EA, bebaskan resource),    |
//|   pakai handle chart, set g_indiOwned=false. Sekali switch, selesai|
//|   — tidak retry lagi.                                              |
//+------------------------------------------------------------------+
void TryReuseChartIndicator()
{
   if(!g_indiOwned) return;                       // sudah reuse, tak perlu
   ulong nowMs = GetTickCount64();
   if(g_lastIndRetryMs != 0 && (nowMs - g_lastIndRetryMs) < 60000) return;
   g_lastIndRetryMs = nowMs;

   long h = FindChartIndicatorHandle("HybridBasis(");
   if(h == INVALID_HANDLE || h == 0) return;       // visual IND belum ada

   //--- visual IND ketemu → release fallback iCustom + switch.
   IndicatorRelease(g_indiHandle);
   g_indiHandle = (int)h;
   g_indiOwned  = false;
   PrintFormat("🔄 Switch IND: fallback iCustom → visual chart (handle=%d) | pipe _EA dilepas, single instance aktif",
               g_indiHandle);
   PrintIndConfigChecklist();
}

//+------------------------------------------------------------------+
//| ONTICK — dipanggil setiap tick chart                             |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- P3 v1.27: refresh mirror flag dari GlobalVariable + publish state untuk panel indikator
   if(InpShadowMode)
   {
      RefreshShadowMirror();
      PublishShadowGV();
   }
   //--- v1.38 EXT: pump pipe + heartbeat (SEBELUM guard enable — perintah brain &
   //    emergency harus dilayani walau InpEnableSignals=false; EnableSignals hanya
   //    memblok eksekusi OPEN di ExtExecuteOpen)
   if(g_extActive)
   {
      ExtPump();
      ExtRefreshHeartbeat();
      ExtHeartbeatCheck();
   }
   if(!InpEnableSignals && !g_extActive) return;
   //--- v1.31: bila fallback iCustom aktif (g_indiOwned), tiap 60s coba switch ke
   //    visual IND chart (selesai loading setelah EA init). Lihat TryReuseChartIndicator.
   TryReuseChartIndicator();
   if(g_indiHandle == INVALID_HANDLE) return;
   if(InpDataSource == DATA_PIPE && !g_isMaster && !g_extActive) return;

   //--- PIPE master: pump I/O + async ack polling (NON-BLOCKING)
   //    P3: skip pipe housekeeping saat shadow mode (no slave needed)
   if(InpDataSource == DATA_PIPE && g_isMaster && !InpShadowMode && !g_extActive)
   {
      HousekeepingServer();
      HousekeepingClient();
      DrainClientPipe();
      PipePoll();              // async ack/timeout → set g_pipeResult
      HandlePipeResult();      // transisi g_inXPos + armed reset + cooldown
      MasterRepairCheck();
   }

   //--- v1.38 EXT: bar-gate pakai simbol chart (slave PIPE: g_mainSym = simbol remote)
   datetime closedBar = iTime((g_extActive ? _Symbol : g_mainSym), g_chartTF, 1);
   if(closedBar == 0) return;
   if(closedBar == g_lastProcessedBar) return;

   //--- Jangan evaluasi bar baru saat pipe masih pending (state belum final)
   if(InpDataSource == DATA_PIPE && g_pipe.phase != PP_IDLE) return;

   if(!ReadClosedBar()) return;
   if(g_basisT == EMPTY_VALUE || g_maT == EMPTY_VALUE ||
      g_upT == EMPTY_VALUE || g_loT == EMPTY_VALUE)
      return;

   //--- v1.30 Opsi A: sanity-check buffer IND (reuse path) — pastikan MA di-antara
   //    band & urutan upper>lower. Bila IND chart config salah (mis. band method beda),
   //    user bisa melihat chart normal tapi EA baca buffer tak konsisten. Log throttle 60s.
   if(!g_indiOwned)
   {
      static datetime lastSanityWarn = 0;
      datetime now = TimeCurrent();
      bool sane = (g_loT <= g_maT + 1e-9) && (g_maT <= g_upT + 1e-9) && (g_upT > g_loT);
      if(!sane && now - lastSanityWarn >= 60)
      {
         PrintFormat("⚠️ Buffer IND tak konsisten | lo=%.6f ma=%.6f up=%.6f — cek config chart IND (band method/MA period). basis=eksekusi mungkin divergen.",
                     g_loT, g_maT, g_upT);
         lastSanityWarn = now;
      }
   }

   g_lastProcessedBar = closedBar;

   //--- P3: shadow mode tidak butuh SPEC slave (no real broker pipe).
   //    HEDGE_CONTRACT_VALUE/OLS_PRICE di shadow pakai tick value lokal sebagai proxy.
   if(!g_extActive && !InpShadowMode && InpDataSource == DATA_PIPE && g_isMaster &&
      (InpHedgeMode == HEDGE_CONTRACT_VALUE || InpHedgeMode == HEDGE_DYNAMIC ||
       InpHedgeMode == HEDGE_OLS_PRICE) &&
      g_slaveTickValue <= 0.0)
   {
      static ulong lastSpecWaitLogMs = 0;
      ulong nowMs = GetTickCount64();
      if(nowMs - lastSpecWaitLogMs > 60000)
      {
         PrintFormat("⏳ [Master] SPEC slave belum siap");
         lastSpecWaitLogMs = nowMs;
      }
      return;
   }

   //--- v1.38 EXT: lot ditentukan brain — hedge ratio lokal tak dipakai
   if(!g_extActive)
   {
      if(InpHedgeMode == HEDGE_DYNAMIC)            UpdateDynamicHedgeRatio();
      else if(InpHedgeMode == HEDGE_CONTRACT_VALUE) UpdateContractValueHedgeRatio();
      else if(InpHedgeMode == HEDGE_OLS_PRICE)      UpdateOLSHedgeRatio();
   }

   g_barsElapsed++;
   //--- v1.38 EXT: tanpa warmup early-return (brain otoritas; gate P2a tetap via barsElapsed)
   if(!g_extActive && g_barsElapsed < InpPipeWarmupBars) return;

   //--- P4: refresh aggregate risk + drawdown brake sebelum FSM
   AggRefresh();
   AggUpdateDDBrake();

   //--- v1.38: EXT → fail-safe (z-stop/failover exit); legacy → FSM lengkap
   if(g_extActive) ExtFailSafeTick();
   else            ProcessSignalFSM();

   if(g_cooldownLeft > 0 && g_lastProcessedBar != g_cooldownSetBar)
      g_cooldownLeft--;
}

//+------------------------------------------------------------------+
//| Baca buffer indikator untuk bar tertutup T dan T-1              |
//+------------------------------------------------------------------+
bool ReadClosedBar()
{
   double basis[], ma[], up[], lo[];
   ArraySetAsSeries(basis, true);
   ArraySetAsSeries(ma,    true);
   ArraySetAsSeries(up,    true);
   ArraySetAsSeries(lo,    true);
   if(CopyBuffer(g_indiHandle, 0, 1, 3, basis) < 3) return false;
   if(CopyBuffer(g_indiHandle, 2, 1, 3, ma)    < 3) return false;
   if(CopyBuffer(g_indiHandle, 3, 1, 3, up)    < 3) return false;
   if(CopyBuffer(g_indiHandle, 4, 1, 3, lo)    < 3) return false;
   g_basisT    = basis[0]; g_basisPrev = basis[1];
   g_maT       = ma[0];    g_maPrev    = ma[1];
   g_upT       = up[0];    g_upPrev    = up[1];
   g_loT       = lo[0];    g_loPrev    = lo[1];
   return true;
}

//+------------------------------------------------------------------+
//| Z-SCORE STOP-LOSS (P1) — proteksi structural break               |
//|   z = (basisT - maT) / stdDev(residual)                          |
//|   stdDev dihitung dari residual = basis - MA sepanjang lookback. |
//|   Residual (bukan raw basis) → drift mean terserap MA, stdDev    |
//|   mengukur spread di sekitar MA — proxy mean-reversion jujur.    |
//|   Bukan dari band: band QUANTILE/ADAPTIVE bukan K×stdDev konsisten|
//+------------------------------------------------------------------+
double CalcResidualStdDev(int lookback)
{
   if(g_indiHandle == INVALID_HANDLE) return 0.0;
   if(lookback < 5) return 0.0;
   double basis[], ma[];
   ArraySetAsSeries(basis, true);
   ArraySetAsSeries(ma,    true);
   if(CopyBuffer(g_indiHandle, 0, 1, lookback, basis) < lookback) return 0.0;
   if(CopyBuffer(g_indiHandle, 2, 1, lookback, ma)    < lookback) return 0.0;
   double resid[];
   ArrayResize(resid, lookback);
   int valid = 0;
   for(int i = 0; i < lookback; i++)
   {
      if(basis[i] == EMPTY_VALUE || ma[i] == EMPTY_VALUE) continue;
      resid[valid++] = basis[i] - ma[i];
   }
   if(valid < 5) return 0.0;
   double mean = 0.0;
   for(int i = 0; i < valid; i++) mean += resid[i];
   mean /= (double)valid;
   double sumSq = 0.0;
   for(int i = 0; i < valid; i++) sumSq += (resid[i] - mean) * (resid[i] - mean);
   if(valid <= 1) return 0.0;
   return MathSqrt(sumSq / (double)(valid - 1));
}

//+------------------------------------------------------------------+
//| Hitung z-score current bar dari residual stdDev                  |
//|   Return 0.0 bila data tidak valid (filter aman).                |
//+------------------------------------------------------------------+
double CalcZScore()
{
   if(g_basisT == EMPTY_VALUE || g_maT == EMPTY_VALUE) return 0.0;
   double sd = CalcResidualStdDev(InpZScoreLookback);
   if(sd <= 0.0) return 0.0;
   return (g_basisT - g_maT) / sd;
}

//+------------------------------------------------------------------+
//| HURST EXPONENT (R/S sederhana) — P2a                             |
//|   H < 0.5 → mean-reverting. H > 0.5 → trending.                  |
//|   Implementasi: 1 blok, R = max(cumsum) - min(cumsum) dari seri  |
//|   mean-adjusted, S = stdDev sample, H = log(R/S)/log(n).         |
//|                                                                  |
//|   v1.36: opsional Anis-Lloyd bias correction (InpHurstBiasCorr).|
//|   Single-block R/S pada sampel kecil (N<200) overestimate H untuk |
//|   random walk: N=120 acak sering H≈0.55 padahal teoritis 0.5.    |
//|   v1.37 FIX koreksi (domain log):                              |
//|     E[R/S]_RW = ((n-0.5)/n) * sqrt(2/(n*pi)) * Σ sqrt((n-i)/i)   |
//|     bias = log(E[R/S]_RW)/log(n) - 0.5                           |
//|     H_corrected = H_raw - bias                                   |
//+------------------------------------------------------------------+
double CalcHurst(double &series[], int n, bool correctBias = false)
{
   if(n < 10) return 0.5;
   double mean = 0.0;
   for(int i = 0; i < n; i++) mean += series[i];
   mean /= (double)n;
   double cum = 0.0, mx = -DBL_MAX, mn = DBL_MAX;
   for(int i = 0; i < n; i++)
   {
      cum += (series[i] - mean);
      if(cum > mx) mx = cum;
      if(cum < mn) mn = cum;
   }
   double R = mx - mn;
   double sumSq = 0.0;
   for(int i = 0; i < n; i++) sumSq += (series[i] - mean) * (series[i] - mean);
   if(n <= 1) return 0.5;
   double S = MathSqrt(sumSq / (double)(n - 1));
   if(S <= 0.0 || R <= 0.0) return 0.5;
   double H = MathLog(R / S) / MathLog((double)n);

   if(!correctBias) return H;

   //--- v1.37 FIX: Anis-Lloyd bias correction — domain log (Weron).
   //    E[R/S] untuk random walk panjang-n ≈ √(πn/2): n=120 → E[R/S] ≈ 12.5
   //    (BUKAN ≈ 0.5). Formula v1.36 lama salah kurang dimensi:
   //    bias = E[R/S] - 0.5 ≈ 12 → Hc selalu negatif → clamp 0
   //    → lengan Hurst filter P2a no-op saat koreksi ON.
   //    Fix: E[H] = log(E[R/S])/log(n)
   //         bias = log(E[R/S])/log(n) - 0.5  (n=120 → ≈ 0.028)
   //         H_corrected = H_raw - bias.
   double sum = 0.0;
   for(int i = 1; i < n; i++)
      sum += MathSqrt((double)(n - i) / (double)i);
   double expectedRS = ((double)n - 0.5) / (double)n * MathSqrt(2.0 / (M_PI * (double)n)) * sum;
   double bias = MathLog(expectedRS) / MathLog((double)n) - 0.5;
   double Hc = H - bias;
   //--- Safety clamp: jaga agar H tetap di [0, 1] (range fisik Hurst)
   if(Hc < 0.0) Hc = 0.0;
   if(Hc > 1.0) Hc = 1.0;
   return Hc;
}

//+------------------------------------------------------------------+
//| DICKEY-FULLER lag=0 — P2a                                        |
//|   Regresi: Δy[t] = α + γ·y[t-1] + ε[t].                          |
//|   γ = Cov(Δy, y_{-1}) / Var(y_{-1}).                              |
//|   SE(γ) = σ / sqrt(Σ(y_{-1} - mean_y_{-1})²).                    |
//|   t = γ / SE(γ). H0: γ=0 (unit root). Reject bila t < kritis.    |
//|   Catatan: ini Dickey-Fuller klasik (lag=0), BUKAN ADF penuh.    |
//|   Kritis MacKinnon DF(0) 5% (tanpa konstanta) ≈ -2.86.          |
//+------------------------------------------------------------------+
double CalcDFStat(double &series[], int n)
{
   if(n < 10) return 0.0;
   //--- Δy[t] = y[t] - y[t-1] untuk t=1..n-1; y_{-1}[t] = y[t-1]
   int m = n - 1;
   double dy[], ylag[];
   ArrayResize(dy, m);
   ArrayResize(ylag, m);
   for(int i = 0; i < m; i++)
   {
      dy[i]   = series[i + 1] - series[i];
      ylag[i] = series[i];
   }
   double meanDy = 0.0, meanYlag = 0.0;
   for(int i = 0; i < m; i++) { meanDy += dy[i]; meanYlag += ylag[i]; }
   meanDy  /= (double)m;
   meanYlag /= (double)m;
   double cov = 0.0, varYlag = 0.0;
   for(int i = 0; i < m; i++)
   {
      cov     += (dy[i] - meanDy)   * (ylag[i] - meanYlag);
      varYlag += (ylag[i] - meanYlag) * (ylag[i] - meanYlag);
   }
   if(varYlag <= 0.0) return 0.0;
   double gamma = cov / varYlag;
   //--- residuals & σ²
   double alpha = meanDy - gamma * meanYlag;
   double sumSq = 0.0;
   for(int i = 0; i < m; i++)
   {
      double pred = alpha + gamma * ylag[i];
      sumSq += (dy[i] - pred) * (dy[i] - pred);
   }
   if(m <= 2) return 0.0;
   double sigma2 = sumSq / (double)(m - 2);
   double se = MathSqrt(sigma2 / varYlag);
   if(se <= 0.0) return 0.0;
   return gamma / se;
}

//+------------------------------------------------------------------+
//| Mean-reversion filter gate — P2a                                 |
//|   Return true = entry diizinkan. Return false = blok entry.     |
//|   Menggunakan residual = basis - MA dari indikator buffer.       |
//+------------------------------------------------------------------+
bool MRSeparatorFilterOK()
{
   if(!InpUseMRFilter) return true;
   if(g_barsElapsed < InpMRFilterMinBars) return false;
   if(g_indiHandle == INVALID_HANDLE) return false;
   int lb = InpMRFilterLookback;
   double basis[], ma[];
   ArraySetAsSeries(basis, true);
   ArraySetAsSeries(ma,    true);
   if(CopyBuffer(g_indiHandle, 0, 1, lb, basis) < lb) return false;
   if(CopyBuffer(g_indiHandle, 2, 1, lb, ma)    < lb) return false;
   double resid[];
   ArrayResize(resid, lb);
   int valid = 0;
   for(int i = 0; i < lb; i++)
   {
      if(basis[i] == EMPTY_VALUE || ma[i] == EMPTY_VALUE) continue;
      resid[valid++] = basis[i] - ma[i];
   }
   if(valid < 10) return false;
   double H = CalcHurst(resid, valid, InpHurstBiasCorrection);
   double t = CalcDFStat(resid, valid);
   //--- H < threshold (mean-revert) AND t < critical (stationer)
   bool hurstOk = (H < InpHurstThreshold);
   bool dfOk    = (t < InpADFThreshold);
   static ulong lastLogMs = 0;
   ulong nowMs = GetTickCount64();
   if(nowMs - lastLogMs > 30000)
   {
      //--- v1.36: peringatan khusus bila H di area bias (0.50-0.60) dan koreksi
      //    dinonaktifkan → user mungkin mendapatkan false positive.
      string biasWarn = "";
      if(!InpHurstBiasCorrection && H > 0.50 && H < 0.65)
         biasWarn = " | ⚠️ Area bias (N kecil) — pertimbangkan InpHurstBiasCorrection=true";
      PrintFormat("🔍 MR-filter: H=%.3f (th<%.2f)%s | DF t=%.3f (th<%.2f) | %s",
                  H, InpHurstThreshold, biasWarn, t, InpADFThreshold,
                  (hurstOk && dfOk ? "ALLOW" : "BLOCK"));
      lastLogMs = nowMs;
   }
   return (hurstOk && dfOk);
}

//+------------------------------------------------------------------+
//| FSM — replika logika indikator                                   |
//+------------------------------------------------------------------+
void ProcessSignalFSM()
{
   bool transitionDone = false;

   //--- Jangan increment expiry saat pipe pending (anti false-expire saat OPEN async berjalan)
   if(g_pipe.phase == PP_IDLE)
   {
      if(g_armedSell) g_armedSellBarsAgo++;
      if(g_armedBuy)  g_armedBuyBarsAgo++;
   }

   //--- MEAN-REVERSION FILTER (P2a): blok ARM baru bila spread non-stationer.
   //    Posisi terbuka tetap diizinkan EXIT (MA cross, z-stop) — tidak boleh
   //    menahan trader saat structural break. Filter hanya mengunci entry baru.
   bool mrFilterOK = MRSeparatorFilterOK();
   if(!mrFilterOK)
   {
      //--- Reset armed untuk arah yang belum terbuka. Bila sudah di posisi,
      //    FSM tetap jalan di blok g_inSellPos/g_inBuyPos (exit & averaging off).
      if(!g_inSellPos) { g_armedSell = false; g_armedSellBarsAgo = 0; }
      if(!g_inBuyPos)  { g_armedBuy  = false; g_armedBuyBarsAgo  = 0; }
   }

   //--- MULTI-PAIR AGGREGATE RISK GATE (P4): blok entry baru bila:
   //    - drawdown brake aktif (g_ddBrakeLeft > 0), atau
   //    - total lots Main across instances melebihi InpMaxAggLotsMain, atau
   //    - total notional USD melebihi InpMaxAggNotionalUSD.
   //    Exit posisi terbuka tetap diizinkan.
   bool aggEntryOK = AggEntryAllowed(CalcLotMain());
   if(!aggEntryOK)
   {
      if(!g_inSellPos) { g_armedSell = false; g_armedSellBarsAgo = 0; }
      if(!g_inBuyPos)  { g_armedBuy  = false; g_armedBuyBarsAgo  = 0; }
   }

   //=== SELL SIDE ===
   if(g_inSellPos)
   {
      bool crossUpMA = (g_basisPrev < g_maPrev) && (g_basisT >= g_maT);
      if(crossUpMA)
      {
         CloseBasisPosition(true);
         g_inSellPos = false;
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
         g_armedSellExpired = false;
         g_cooldownLeft = EffectiveCooldown();
         g_cooldownSetBar = g_lastProcessedBar;
         transitionDone = true;
      }
      //--- Z-SCORE STOP-LOSS (P1): cek terpisah dari crossUpMA.
      //    Bila z lewat threshold → exit, set transitionDone. Bila tidak, lanjut averaging.
      if(!transitionDone && InpZScoreStopLoss > 0.0 && g_barsElapsed >= InpZScoreMinBars &&
         g_pipe.phase == PP_IDLE)
      {
         double z = CalcZScore();
         if(z > InpZScoreStopLoss)
         {
            PrintFormat("🛑 Z-STOP SELL exit | z=%.2f > %.2f | basis=%.5f MA=%.5f",
                        z, InpZScoreStopLoss, g_basisT, g_maT);
            CloseBasisPosition(true);
            g_inSellPos = false;
            g_armedSell = false;
            g_armedSellBarsAgo = 0;
            g_armedSellExpired = true;  // anti re-entry arah sama sampai basis pulih
            g_cooldownLeft = EffectiveCooldown();
            g_cooldownSetBar = g_lastProcessedBar;
            transitionDone = true;
         }
      }
      if(!transitionDone && InpAllowAveraging && g_cooldownLeft == 0)
      {
         if(g_armedSellExpired && (g_basisT <= g_upT || g_basisT <= g_maT))
            g_armedSellExpired = false;
         if(g_basisT > g_upT && g_basisT > g_maT && !g_armedSellExpired)
         {
            if(!g_armedSell) { g_armedSell = true; g_armedSellBarsAgo = 0; }
         }
         if(g_armedSell && g_basisT <= g_maT) { g_armedSell = false; g_armedSellBarsAgo = 0; }
         if(g_armedSell && InpArmedExpiryBars > 0 && g_armedSellBarsAgo > InpArmedExpiryBars)
         { g_armedSell = false; g_armedSellBarsAgo = 0; g_armedSellExpired = true; }
         bool crossDownUpper = (g_basisPrev > g_upPrev) && (g_basisT < g_upT);
         if(aggEntryOK && LiquidityFilterOK() &&
            g_armedSell && crossDownUpper && g_basisT > g_maT &&
            g_armedSellBarsAgo >= g_effConfirmationBars &&
            PriceModeAllowsEntry(true))
         {
            if(OpenBasisPosition(true))
            {
               g_armedSell = false;
               g_armedSellBarsAgo = 0;
               transitionDone = true;
            }
         }
      }
   }
   else if(!transitionDone && !g_inBuyPos)
   {
      if(g_armedSellExpired && (g_basisT <= g_upT || g_basisT <= g_maT))
         g_armedSellExpired = false;
      if(g_armedSell && InpArmedExpiryBars > 0 && g_armedSellBarsAgo > InpArmedExpiryBars)
      {
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
         g_armedSellExpired = true;
      }
      if(g_armedSell && g_basisT <= g_maT) { g_armedSell = false; g_armedSellBarsAgo = 0; }
      if(g_basisT > g_upT && g_basisT > g_maT && !g_armedSellExpired)
      {
         if(!g_armedSell) { g_armedSell = true; g_armedSellBarsAgo = 0; }
      }
      bool crossDownUpper = (g_basisPrev > g_upPrev) && (g_basisT < g_upT);
      if(aggEntryOK && LiquidityFilterOK() &&
         g_armedSell && crossDownUpper && g_basisT > g_maT &&
         g_armedSellBarsAgo >= g_effConfirmationBars && g_cooldownLeft == 0 &&
         PriceModeAllowsEntry(true))
      {
         if(OpenBasisPosition(true))
         {
            g_inSellPos = true;
            g_armedSell = false;
            g_armedSellBarsAgo = 0;
            transitionDone = true;
         }
      }
   }

   //=== BUY SIDE ===
   if(g_inBuyPos)
   {
      bool crossDownMA = (g_basisPrev > g_maPrev) && (g_basisT <= g_maT);
      if(crossDownMA)
      {
         CloseBasisPosition(false);
         g_inBuyPos = false;
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
         g_armedBuyExpired = false;
         g_cooldownLeft = EffectiveCooldown();
         g_cooldownSetBar = g_lastProcessedBar;
         transitionDone = true;
      }
      //--- Z-SCORE STOP-LOSS (P1): cek terpisah dari crossDownMA.
      //    Bila z lewat threshold → exit. Bila tidak, lanjut averaging.
      if(!transitionDone && InpZScoreStopLoss > 0.0 && g_barsElapsed >= InpZScoreMinBars &&
         g_pipe.phase == PP_IDLE)
      {
         double z = CalcZScore();
         if(z < -InpZScoreStopLoss)
         {
            PrintFormat("🛑 Z-STOP BUY exit | z=%.2f < -%.2f | basis=%.5f MA=%.5f",
                        z, InpZScoreStopLoss, g_basisT, g_maT);
            CloseBasisPosition(false);
            g_inBuyPos = false;
            g_armedBuy = false;
            g_armedBuyBarsAgo = 0;
            g_armedBuyExpired = true;
            g_cooldownLeft = EffectiveCooldown();
            g_cooldownSetBar = g_lastProcessedBar;
            transitionDone = true;
         }
      }
      if(!transitionDone && InpAllowAveraging && g_cooldownLeft == 0)
      {
         if(g_armedBuyExpired && (g_basisT >= g_loT || g_basisT >= g_maT))
            g_armedBuyExpired = false;
         if(g_basisT < g_loT && g_basisT < g_maT && !g_armedBuyExpired)
         {
            if(!g_armedBuy) { g_armedBuy = true; g_armedBuyBarsAgo = 0; }
         }
         if(g_armedBuy && g_basisT >= g_maT) { g_armedBuy = false; g_armedBuyBarsAgo = 0; }
         if(g_armedBuy && InpArmedExpiryBars > 0 && g_armedBuyBarsAgo > InpArmedExpiryBars)
         { g_armedBuy = false; g_armedBuyBarsAgo = 0; g_armedBuyExpired = true; }
         bool crossUpLower = (g_basisPrev < g_loPrev) && (g_basisT > g_loT);
         if(aggEntryOK && LiquidityFilterOK() &&
            g_armedBuy && crossUpLower && g_basisT < g_maT &&
            g_armedBuyBarsAgo >= g_effConfirmationBars &&
            PriceModeAllowsEntry(false))
         {
            if(OpenBasisPosition(false))
            {
               g_armedBuy = false;
               g_armedBuyBarsAgo = 0;
               transitionDone = true;
            }
         }
      }
   }
   else if(!transitionDone && !g_inSellPos)
   {
      if(g_armedBuyExpired && (g_basisT >= g_loT || g_basisT >= g_maT))
         g_armedBuyExpired = false;
      if(g_armedBuy && InpArmedExpiryBars > 0 && g_armedBuyBarsAgo > InpArmedExpiryBars)
      {
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
         g_armedBuyExpired = true;
      }
      if(g_armedBuy && g_basisT >= g_maT) { g_armedBuy = false; g_armedBuyBarsAgo = 0; }
      if(g_basisT < g_loT && g_basisT < g_maT && !g_armedBuyExpired)
      {
         if(!g_armedBuy) { g_armedBuy = true; g_armedBuyBarsAgo = 0; }
      }
      bool crossUpLower = (g_basisPrev < g_loPrev) && (g_basisT > g_loT);
      if(aggEntryOK && LiquidityFilterOK() &&
         g_armedBuy && crossUpLower && g_basisT < g_maT &&
         g_armedBuyBarsAgo >= g_effConfirmationBars && g_cooldownLeft == 0 &&
         PriceModeAllowsEntry(false))
      {
         if(OpenBasisPosition(false))
         {
            g_inBuyPos = true;
            g_armedBuy = false;
            g_armedBuyBarsAgo = 0;
            transitionDone = true;
         }
      }
   }

   if(transitionDone) SaveState();
}

//+------------------------------------------------------------------+
//| Hitung lot kaki Main                                             |
//+------------------------------------------------------------------+
double CalcLotMain()
{
   return NormalizeLot(g_mainSym, InpLotSize);
}

//+------------------------------------------------------------------+
//| Normalisasi lot sesuai spec broker                               |
//+------------------------------------------------------------------+
double NormalizeLot(const string sym, double lot)
{
   double minL = SymbolInfoDouble(sym, SYMBOL_VOLUME_MIN);
   double maxL = SymbolInfoDouble(sym, SYMBOL_VOLUME_MAX);
   double step = SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP);
   if(step <= 0) step = 0.01;
   lot = MathFloor(lot / step + 1e-9) * step;
   lot = MathMax(minL, MathMin(maxL, lot));
   return lot;
}

//+------------------------------------------------------------------+
//| SHADOW EXECUTION (P3) — paper-trade logger                       |
//|   Menulis 1 baris CSV per aksi OPEN/CLOSE dengan konteks penuh.   |
//|   Tidak ada order broker, tidak ada pipe command. State posisi   |
//|   (g_inXPos) berfungsi sebagai state shadow untuk kontinuitas    |
//|   FSM lintas bar.                                                |
//+------------------------------------------------------------------+
void ShadowWriteHeader()
{
   if(g_shadowFile == "") return;
   if(g_shadowHeaderWritten) return;
   //--- Append-safe: gunakan FILE_READ|FILE_WRITE (BUKAN FILE_WRITE yang truncate).
   //    Hanya tulis header bila file kosong/new — menjaga "false=append" semantics
   //    agar restart tanpa InpShadowResetCSV tidak menghapus riwayat trade lama.
   int flags = FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE;
   if(InpAggUseCommonFolder) flags |= FILE_COMMON;
   int h = FileOpen(g_shadowFile, flags, ',');
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   if(FileTell(h) == 0)
   {
      FileWrite(h,
         "trade_id","timestamp","action","side","averaging",
         "basis","ma","upper","lower","zscore",
         "mr_H","mr_DF","mr_filter",
         "price_main","price_overlay","lot_main","lot_overlay","hedge_ratio",
         "equity","magic","main_sym","overlay_sym");
   }
   FileClose(h);
   g_shadowHeaderWritten = true;
}

void ShadowLogTrade(const string action, bool isSellSide, bool isAveraging,
                    double lotMain, double lotOver)
{
   if(g_shadowFile == "") return;
   if(!g_shadowHeaderWritten) ShadowWriteHeader();
   g_shadowTradeId++;
   double z = (InpZScoreStopLoss > 0.0) ? CalcZScore() : 0.0;
   double H = 0.0, tDF = 0.0;
   if(InpUseMRFilter)
   {
      int lb = InpMRFilterLookback;
      double basis[], ma[];
      ArraySetAsSeries(basis, true); ArraySetAsSeries(ma, true);
      if(CopyBuffer(g_indiHandle, 0, 1, lb, basis) >= lb &&
         CopyBuffer(g_indiHandle, 2, 1, lb, ma)    >= lb)
      {
         double resid[]; ArrayResize(resid, lb);
         int valid = 0;
         for(int i = 0; i < lb; i++)
         {
            if(basis[i] == EMPTY_VALUE || ma[i] == EMPTY_VALUE) continue;
            resid[valid++] = basis[i] - ma[i];
         }
         if(valid >= 10) { H = CalcHurst(resid, valid, InpHurstBiasCorrection); tDF = CalcDFStat(resid, valid); }
      }
   }
   symMain.RefreshRates();
   double priceM = (isSellSide) ? symMain.Ask() : symMain.Bid();
   double priceO = 0.0;
   if(InpDataSource == DATA_LOCAL) { symOverlay.RefreshRates(); priceO = (isSellSide) ? symOverlay.Bid() : symOverlay.Ask(); }
   int flags = FILE_READ | FILE_WRITE | FILE_CSV | FILE_ANSI | FILE_SHARE_READ | FILE_SHARE_WRITE;
   if(InpAggUseCommonFolder) flags |= FILE_COMMON;
   int h = FileOpen(g_shadowFile, flags, ',');
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   FileWrite(h,
      (int)g_shadowTradeId,
      TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
      action,
      (isSellSide ? "SELL" : "BUY"),
      (isAveraging ? "Y" : "N"),
      DoubleToString(g_basisT, 5),
      DoubleToString(g_maT, 5),
      DoubleToString(g_upT, 5),
      DoubleToString(g_loT, 5),
      DoubleToString(z, 3),
      DoubleToString(H, 3),
      DoubleToString(tDF, 2),
      (MRSeparatorFilterOK() ? "ALLOW" : "BLOCK"),
      DoubleToString(priceM, g_mainDigits),
      DoubleToString(priceO, g_overlayDigits),
      DoubleToString(lotMain, 2),
      DoubleToString(lotOver, 2),
      DoubleToString(g_hedgeRatio, 4),
      DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2),
      (long)g_magic,
      g_mainSym,
      g_overlaySym);
   FileClose(h);
   PrintFormat("🎭 SHADOW %s %s avg=%s | lotM=%.2f lotO=%.2f basis=%.5f MA=%.5f z=%.2f | trade_id=%I64u",
              action, (isSellSide ? "SELL" : "BUY"), (isAveraging ? "Y" : "N"),
              lotMain, lotOver, g_basisT, g_maT, z, g_shadowTradeId);
}

//+------------------------------------------------------------------+
//| SHADOW Open — paper trade entry. Update g_inXPos untuk FSM flow. |
//| v1.27: track entry price/side/lot untuk perhitungan P/L virtual    |
//|       saat CLOSE, dan update last entry timestamp.                |
//+------------------------------------------------------------------+
bool ShadowOpenBasisPosition(bool isSellSide)
{
   double lotMain = CalcLotMain();
   double lotOver;
   if(InpDataSource == DATA_PIPE && g_isMaster)
      lotOver = lotMain * g_hedgeRatio;
   else
      lotOver = NormalizeLot(g_overlaySym, lotMain * g_hedgeRatio);
   if(lotMain <= 0 || lotOver <= 0) return false;
   bool isAveraging = (isSellSide && g_inSellPos) || (!isSellSide && g_inBuyPos);
   ShadowLogTrade("OPEN", isSellSide, isAveraging, lotMain, lotOver);
   //--- P3 v1.27: track entry state untuk P/L virtual pada CLOSE berikutnya
   symMain.RefreshRates();
   g_shadowEntryPriceMain = (isSellSide) ? symMain.Bid() : symMain.Ask();
   g_shadowEntrySide       = isSellSide ? 1 : 2;
   g_shadowEntryLotMain    = lotMain;
   g_shadowLastEntryTime   = TimeCurrent();
   if(InpShadowPersistState) SaveShadowState();
   return true;  // FSM transisi g_inXPos=true (state shadow)
}

//+------------------------------------------------------------------+
//| SHADOW Close — paper trade exit. State clear sinkron di FSM.     |
//| v1.27: compute realized virtual P/L (account currency), update   |
//|       win/loss counter + gross profit/loss, clear entry state,   |
//|       update last exit timestamp.                                |
//+------------------------------------------------------------------+
void ShadowCloseBasisPosition(bool isSellSide)
{
   double lotMain = CalcLotMain();
   double lotOver;
   if(InpDataSource == DATA_PIPE && g_isMaster)
      lotOver = lotMain * g_hedgeRatio;
   else
      lotOver = NormalizeLot(g_overlaySym, lotMain * g_hedgeRatio);
   ShadowLogTrade("CLOSE", isSellSide, false, lotMain, lotOver);
   //--- P3 v1.27: hitung realized virtual P/L (hanya bila entry state valid)
   if(g_shadowEntrySide != 0 && g_shadowEntryPriceMain > 0.0 && g_shadowEntryLotMain > 0.0)
   {
      symMain.RefreshRates();
      double exitPrice = (isSellSide) ? symMain.Ask() : symMain.Bid();
      //--- P/L = (exit - entry) * sign * lot * tickValue/tickSize (account currency)
      double pt    = SymbolInfoDouble(g_mainSym, SYMBOL_POINT);
      double tv    = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_VALUE);
      double ts    = SymbolInfoDouble(g_mainSym, SYMBOL_TRADE_TICK_SIZE);
      double pl    = 0.0;
      if(pt > 0.0 && tv > 0.0 && ts > 0.0)
      {
         double priceDiff = (isSellSide) ? (g_shadowEntryPriceMain - exitPrice)
                                         : (exitPrice - g_shadowEntryPriceMain);
         pl = priceDiff / pt * (tv / ts) * g_shadowEntryLotMain;
      }
      g_shadowPnL += pl;
      if(pl >= 0.0) { g_shadowTradeWins++;   g_shadowGrossProfit += pl; }
      else          { g_shadowTradeLosses++; g_shadowGrossLoss   += -pl; }
      //--- P5 v1.29: loss-aware cooldown — tandai trade terakhir rugi
      g_lastTradeWasLoss = (pl < 0.0);
      PrintFormat("🎭 SHADOW CLOSE P/L=%.2f | cumPnL=%.2f | W=%d L=%d | grossP=%.2f grossL=%.2f",
                  pl, g_shadowPnL, g_shadowTradeWins, g_shadowTradeLosses,
                  g_shadowGrossProfit, g_shadowGrossLoss);
   }
   //--- Clear entry state (virtual position closed)
   g_shadowEntrySide      = 0;
   g_shadowEntryPriceMain = 0.0;
   g_shadowEntryLotMain   = 0.0;
   g_shadowLastExitTime    = TimeCurrent();
   if(InpShadowPersistState) SaveShadowState();
}

//+------------------------------------------------------------------+
//| Buka posisi dua kaki dengan rollback legging risk                |
//+------------------------------------------------------------------+
bool OpenBasisPosition(bool isSellSide)
{
   //--- P3: Shadow mode → paper trade (no broker, no pipe)
   //    v1.27: bila Mirror ON, jalankan virtual log LALU jatuh ke real broker di bawah.
   //    Bila Mirror OFF, behavior identik v1.26 (paper-only, return true).
   if(InpShadowMode)
   {
      ShadowOpenBasisPosition(isSellSide);
      if(!g_shadowMirror) return true;  // v1.26 path: paper-only, FSM transisi
      //--- Mirror: lanjut ke real broker di bawah (fall-through)
   }

   double lotMain = CalcLotMain();
   double lotOver;
   if(InpDataSource == DATA_PIPE && g_isMaster)
      lotOver = lotMain * g_hedgeRatio;
   else
      lotOver = NormalizeLot(g_overlaySym, lotMain * g_hedgeRatio);
   if(lotMain <= 0 || lotOver <= 0) return false;

   //--- P4 v1.28: authoritative aggregate gate (exact lotMain; averaging
   //    termasuk karena semua OPEN lewat sini). Pure-shadow (mirror OFF)
   //    tidak pernah sampai sini — gate FSM di ProcessSignalFSM yang menahan.
   if(!AggEntryAllowed(lotMain)) return false;

   double tpMain = 0.0;
   if(InpTPpoints > 0)
   {
      double ptM = SymbolInfoDouble(g_mainSym, SYMBOL_POINT);
      symMain.RefreshRates();
      double askM = symMain.Ask(), bidM = symMain.Bid();
      tpMain = (isSellSide) ? (askM + InpTPpoints * ptM) : (bidM - InpTPpoints * ptM);
   }
   string cmtM = (isSellSide) ? "HB-SELL-M" : "HB-BUY-M";

   bool isAveraging = (isSellSide && g_inSellPos) || (!isSellSide && g_inBuyPos);
   if(InpDataSource == DATA_PIPE && !isAveraging && g_slaveState != HB3_STATE_FLAT)
      return false;
   //--- Jangan mulai OPEN baru jika pipe masih pending (anti race)
   if(InpDataSource == DATA_PIPE && g_pipe.phase != PP_IDLE) return false;

   trade.SetTypeFilling(GetSupportedFilling(g_mainSym));
   bool ok1;
   if(isSellSide) ok1 = trade.Buy (lotMain, g_mainSym, 0, 0, tpMain, cmtM);
   else           ok1 = trade.Sell(lotMain, g_mainSym, 0, 0, tpMain, cmtM);
   LogTradeResult("Kaki-1 Main", ok1);
   if(!ok1) return false;

   if(InpDataSource == DATA_LOCAL)
   {
      double tpO = 0.0;
      if(InpTPpoints > 0)
      {
         double ptO = SymbolInfoDouble(g_overlaySym, SYMBOL_POINT);
         symOverlay.RefreshRates();
         double askO = symOverlay.Ask(), bidO = symOverlay.Bid();
         tpO = isSellSide ? (bidO - InpTPpoints * ptO) : (askO + InpTPpoints * ptO);
      }
      string cmtO = (isSellSide) ? "HB-SELL-O" : "HB-BUY-O";
      trade.SetTypeFilling(GetSupportedFilling(g_overlaySym));
      bool ok2;
      if(isSellSide) ok2 = trade.Sell(lotOver, g_overlaySym, 0, 0, tpO, cmtO);
      else           ok2 = trade.Buy (lotOver, g_overlaySym, 0, 0, tpO, cmtO);
      uint ret2 = trade.ResultRetcode();
      if(!ok2 && (ret2 == TRADE_RETCODE_REQUOTE || ret2 == TRADE_RETCODE_PRICE_CHANGED ||
                  ret2 == TRADE_RETCODE_PRICE_OFF))
      {
         symOverlay.RefreshRates();
         if(isSellSide) ok2 = trade.Sell(lotOver, g_overlaySym, 0, 0, tpO, cmtO);
         else           ok2 = trade.Buy (lotOver, g_overlaySym, 0, 0, tpO, cmtO);
      }
      LogTradeResult("Kaki-2 Overlay (LOCAL)", ok2);
      if(!ok2)
      {
         CloseMagicPositions(g_mainSym);
         return false;
      }
   }
   else
   {
      //--- ASYNC (v1.25): kirim OPEN, return false. PipePoll + HandlePipeResult
      //    akan transisi g_inXPos saat ack tiba (anti blocking OnTick).
      //    P3 v1.27 fix: skip pipe send saat shadow+mirror — slave leg virtual
      //    (sudah di-log via ShadowOpenBasisPosition). PipePoll di-skip di OnTick
      //    shadow mode (line 1877 guard !InpShadowMode), jadi pipe send di sini
      //    akan stuck g_pipe.phase=PP_OPEN_SENT → EA freeze.
      if(InpShadowMode && g_shadowMirror) return true;
      double tpPoints = InpTPpoints;
      bool sent = PipeSendCommand(HB3_CMD_OPEN, isSellSide, lotOver, tpPoints,
                                  (ulong)InpLegTimeoutMs, isAveraging, false);
      if(!sent)
      {
         // TX gagal → rollback kaki-1 Main synchronously
         g_metrics.orphanDet++;
         g_metrics.orphanDetMs = GetTickCount64();
         CloseMagicPositions(g_mainSym);
         g_metrics.orphanFix++;
         if(g_metrics.orphanDetMs > 0)
            g_metrics.lastRecoverLatencyMs = GetTickCount64() - g_metrics.orphanDetMs;
         SaveState();
         return false;
      }
      // OPEN pending — FSM jangan transisi. HandlePipeResult (via g_pipeResult)
      // akan set g_inXPos=true + reset armed saat ack OK.
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Tutup posisi dua kaki (EXIT)                                     |
//|   Kaki-1 Main: synchronous (broker lokal).                       |
//|   Kaki-2 Overlay: DATA_LOCAL sync; DATA_PIPE async (PipeSendCmd). |
//+------------------------------------------------------------------+
void CloseBasisPosition(bool isSellSide)
{
   //--- P3: Shadow mode → paper trade exit
   //    v1.27: bila Mirror ON, jalankan virtual exit LALU jatuh ke real broker di bawah.
   if(InpShadowMode)
   {
      ShadowCloseBasisPosition(isSellSide);
      if(!g_shadowMirror) return;  // v1.26 path: paper-only exit
      //--- Mirror: lanjut ke real broker close di bawah (fall-through)
   }

   //--- Jangan mulai CLOSE jika pipe masih pending (akan konflik state machine)
   if(InpDataSource == DATA_PIPE && g_pipe.phase != PP_IDLE) return;

   //--- P5 v1.29: capture P/L posisi live SEBELUM close untuk loss-aware cooldown
   CaptureClosedPnL();

   bool cM = CloseMagicPositions(g_mainSym);
   bool cO;
   if(InpDataSource == DATA_LOCAL)
   {
      cO = CloseMagicPositions(g_overlaySym);
   }
   else
   {
      //--- ASYNC: kirim CLOSE, return langsung. MasterRepairCheck retry on fail.
      //    P3 v1.27 fix: skip pipe send saat shadow+mirror — slave leg virtual.
      if(InpShadowMode && g_shadowMirror)
         cO = true;
      else
      {
         bool sent = PipeSendCommand(HB3_CMD_CLOSE, isSellSide, 0.0, 0.0,
                                     (ulong)InpLegTimeoutMs, false, false);
         if(!sent) g_pendingSlaveClose = true;
         else      g_pendingSlaveClose = false;
         cO = true;  // anggap OK; PipePoll set g_pendingSlaveClose=true kalau timeout
      }
   }
}

//+------------------------------------------------------------------+
//| Ada posisi magic pada simbol?                                    |
//+------------------------------------------------------------------+
bool HasMagicPosition(const string sym)
{
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      if(PositionGetString(POSITION_SYMBOL) != sym) continue;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Tutup SEMUA posisi dengan magic g_magic pada simbol tertentu     |
//+------------------------------------------------------------------+
bool CloseMagicPositions(const string sym)
{
   for(int pass = 0; pass < 3; pass++)
   {
      trade.SetTypeFilling(GetSupportedFilling(sym));
      for(int i = PositionsTotal()-1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(!PositionSelectByTicket(ticket)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != sym) continue;
         if(!trade.PositionClose(ticket))
         {
            uint rc = trade.ResultRetcode();
            //--- v1.38.1: 10036 POSITION_CLOSED = posisi sudah tertutup pass
            //    sebelumnya (race deal-konfirmasi) → sukses, jangan dilog error
            if(rc != TRADE_RETCODE_DONE_PARTIAL && rc != TRADE_RETCODE_POSITION_CLOSED)
               PrintFormat("❌ Close gagal | sym=%s | ticket=%I64u | ret=%u",
                           sym, ticket, rc);
         }
      }
      if(!HasMagicPosition(sym)) return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| REKONSILIASI POSISI saat OnInit                                  |
//+------------------------------------------------------------------+
void ReconcilePositions()
{
   if(InpDataSource == DATA_PIPE && !g_isMaster)
   {
      g_slaveInPos = false; g_slaveIsSell = false;
      bool hasOverBuy=false, hasOverSell=false;
      for(int i = PositionsTotal()-1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(!PositionSelectByTicket(ticket)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != g_overlaySym) continue;
         long typ = PositionGetInteger(POSITION_TYPE);
         if(typ == POSITION_TYPE_BUY)  hasOverBuy  = true;
         else                          hasOverSell = true;
      }
      if(hasOverBuy && !hasOverSell)      { g_slaveInPos = true; g_slaveIsSell = false; }
      else if(hasOverSell && !hasOverBuy)  { g_slaveInPos = true; g_slaveIsSell = true;  }
      else if(hasOverBuy && hasOverSell)   CloseMagicPositions(g_overlaySym);
      return;
   }

   if(InpDataSource == DATA_PIPE && g_isMaster)
   {
      g_inSellPos = false; g_inBuyPos = false;
      bool hasMainBuy=false, hasMainSell=false;
      for(int i = PositionsTotal()-1; i >= 0; i--)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0) continue;
         if(!PositionSelectByTicket(ticket)) continue;
         if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
         if(PositionGetString(POSITION_SYMBOL) != g_mainSym) continue;
         long typ = PositionGetInteger(POSITION_TYPE);
         if(typ == POSITION_TYPE_BUY)  hasMainBuy  = true;
         else                          hasMainSell = true;
      }
      if(hasMainBuy && !hasMainSell)       g_inSellPos = true;
      else if(hasMainSell && !hasMainBuy)  g_inBuyPos = true;
      else if(hasMainBuy && hasMainSell)   CloseMagicPositions(g_mainSym);
      return;
   }

   g_inSellPos = false; g_inBuyPos = false;
   bool hasMainBuy=false, hasMainSell=false, hasOverBuy=false, hasOverSell=false;
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      string sym = PositionGetString(POSITION_SYMBOL);
      long   typ = PositionGetInteger(POSITION_TYPE);
      bool isBuy = (typ == POSITION_TYPE_BUY);
      if(sym == g_mainSym)    { if(isBuy) hasMainBuy=true;  else hasMainSell=true;  }
      if(sym == g_overlaySym) { if(isBuy) hasOverBuy=true;  else hasOverSell=true;  }
   }
   bool sellBasis = hasMainBuy  && hasOverSell;
   bool buyBasis  = hasMainSell && hasOverBuy;
   g_inSellPos = sellBasis && !buyBasis;
   g_inBuyPos  = buyBasis  && !sellBasis;

   bool anyLeg = hasMainBuy || hasMainSell || hasOverBuy || hasOverSell;
   bool paired = sellBasis || buyBasis;
   if(anyLeg && !paired)
   {
      CloseMagicPositions(g_mainSym);
      CloseMagicPositions(g_overlaySym);
      g_inSellPos = false; g_inBuyPos = false;
   }
}

//+------------------------------------------------------------------+
//| MASTER REPAIR CHECK — Transaction Integrity loop                 |
//+------------------------------------------------------------------+
void MasterRepairCheck()
{
   if(InpDataSource != DATA_PIPE || !g_isMaster) return;
   ulong nowMs = GetTickCount64();
   if(g_lastRepairMs != 0 && (nowMs - g_lastRepairMs) < REPAIR_RETRY_MS) return;
   g_lastRepairMs = nowMs;
   if(g_lastSlaveSpecMs == 0 || (nowMs - g_lastSlaveSpecMs) > SPEC_MAX_AGE_MS) return;

   bool hasMainBuy=false, hasMainSell=false;
   for(int i = PositionsTotal()-1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != g_magic) continue;
      if(PositionGetString(POSITION_SYMBOL) != g_mainSym) continue;
      if(PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) hasMainBuy = true;
      else                                                       hasMainSell = true;
   }
   bool mainLegs = (hasMainBuy || hasMainSell);
   if(hasMainBuy && hasMainSell) return;

   uint expected = HB3_STATE_FLAT;
   if(hasMainBuy)  expected = HB3_STATE_POS_SELL;
   if(hasMainSell) expected = HB3_STATE_POS_BUY;
   bool slaveOk = ((int)g_slaveState == (int)expected);
   if(mainLegs && slaveOk) return;
   if(!mainLegs && g_slaveState == HB3_STATE_FLAT)
   {
      if(g_pendingSlaveClose) g_pendingSlaveClose = false;
      return;
   }
   if(mainLegs && g_slaveState == HB3_STATE_FLAT)
   {
      g_metrics.orphanDet++;
      g_metrics.orphanDetMs = GetTickCount64();
      CloseMagicPositions(g_mainSym);
      g_metrics.orphanFix++;
      SaveState();
      return;
   }
   g_metrics.orphanDet++;
   g_metrics.orphanDetMs = GetTickCount64();
   //--- ASYNC (v1.25): kirim CLOSE repair, jangan blocking. MasterRepairCheck
   //    retry tiap REPAIR_RETRY_MS. PipePoll tangani ack/timeout.
   bool sent = PipeSendCommand(HB3_CMD_CLOSE, false, 0.0, 0.0,
                               (ulong)REPAIR_ACK_TIMEOUT_MS, false, true);
   if(!sent)
   {
      g_pendingSlaveClose = true;
      PrintFormat("⚠️ Repair CLOSE TX gagal → g_pendingSlaveClose=true");
   }
}

//+------------------------------------------------------------------+
//| Recovery State — persistensi lintas restart                      |
//+------------------------------------------------------------------+
void SaveState()
{
   if(g_stateFile == "") return;
   int h = FileOpen(g_stateFile, FILE_WRITE | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return;
   FileWriteString(h, StringFormat("HBSTATE|%d|%I64d\n", HB_STATE_VERSION, g_magic));
   FileWriteString(h, StringFormat("TXSEQ|%I64u\n",         g_txSeq));
   FileWriteString(h, StringFormat("CMDSEQ|%I64u\n",        g_cmdSeq));
   FileWriteString(h, StringFormat("INSELLPOS|%d\n",        g_inSellPos  ? 1 : 0));
   FileWriteString(h, StringFormat("INBUYPOS|%d\n",         g_inBuyPos   ? 1 : 0));
   FileWriteString(h, StringFormat("SLAVEINPOS|%d\n",       g_slaveInPos ? 1 : 0));
   FileWriteString(h, StringFormat("SLAVEISSELL|%d\n",      g_slaveIsSell ? 1 : 0));
   FileWriteString(h, StringFormat("PENDSLAVECLOSE|%d\n",   g_pendingSlaveClose ? 1 : 0));
   FileWriteString(h, StringFormat("SAVEDMS|%I64u\n",       GetTickCount64()));
   FileWriteString(h, StringFormat("ORPHANDET|%I64u\n",     g_metrics.orphanDet));
   FileWriteString(h, StringFormat("ORPHANFIX|%I64u\n",     g_metrics.orphanFix));
   FileWriteString(h, StringFormat("PIPERECON|%I64u\n",     g_metrics.pipeRecon));
   FileWriteString(h, StringFormat("ACKTO|%I64u\n",         g_metrics.ackTo));
   FileClose(h);
}

//+------------------------------------------------------------------+
//| Load state dari file                                             |
//+------------------------------------------------------------------+
bool LoadState()
{
   if(g_stateFile == "") return false;
   if(!FileIsExist(g_stateFile)) return false;
   int h = FileOpen(g_stateFile, FILE_READ | FILE_TXT | FILE_ANSI);
   if(h == INVALID_HANDLE) return false;
   string content = "";
   while(!FileIsEnding(h))
      content += FileReadString(h) + "\n";
   FileClose(h);

   string lines[];
   int n = StringSplit(content, '\n', lines);
   if(n < 2) return false;

   string hdr[];
   int hn = StringSplit(lines[0], '|', hdr);
   if(hn < 3 || hdr[0] != "HBSTATE") return false;
   int ver = (int)StringToInteger(hdr[1]);
   if(ver != HB_STATE_VERSION) return false;
   long fileMagic = (long)StringToInteger(hdr[2]);
   if(fileMagic != g_magic) return false;

   ulong rTxSeq=0, rCmdSeq=0;
   int   rInSell=0, rInBuy=0, rSlaveIn=0, rSlaveSell=0, rPendClose=0;
   ulong rOrphanDet=0, rOrphanFix=0, rPipeRecon=0, rAckTo=0;
   for(int i = 1; i < n; i++)
   {
      string parts[];
      int pn = StringSplit(lines[i], '|', parts);
      if(pn < 2) continue;
      string key = parts[0], val = parts[1];
      if(key == "TXSEQ")              rTxSeq     = (ulong)StringToInteger(val);
      else if(key == "CMDSEQ")        rCmdSeq    = (ulong)StringToInteger(val);
      else if(key == "INSELLPOS")     rInSell    = (int)StringToInteger(val);
      else if(key == "INBUYPOS")      rInBuy     = (int)StringToInteger(val);
      else if(key == "SLAVEINPOS")    rSlaveIn   = (int)StringToInteger(val);
      else if(key == "SLAVEISSELL")   rSlaveSell = (int)StringToInteger(val);
      else if(key == "PENDSLAVECLOSE") rPendClose = (int)StringToInteger(val);
      else if(key == "ORPHANDET")    rOrphanDet = (ulong)StringToInteger(val);
      else if(key == "ORPHANFIX")    rOrphanFix = (ulong)StringToInteger(val);
      else if(key == "PIPERECON")    rPipeRecon = (ulong)StringToInteger(val);
      else if(key == "ACKTO")        rAckTo    = (ulong)StringToInteger(val);
   }

   g_txSeq = rTxSeq;
   g_cmdSeq = rCmdSeq;
   g_pendingSlaveClose = (rPendClose != 0);
   g_metrics.orphanDet = rOrphanDet;
   g_metrics.orphanFix = rOrphanFix;
   g_metrics.pipeRecon = rPipeRecon;
   g_metrics.ackTo     = rAckTo;
   return true;
}

//+------------------------------------------------------------------+
//| P3 v1.27: Refresh mirror flag dari GlobalVariable                 |
//|   Bila GlobalVariable HB_Shadow_<magic>_Mirror ada, gunakan       |
//|   nilainya (atomic read tiap tick) — menang atas input InpShadow-  |
//|   Mirror. Bila tidak ada, pertahankan nilai input awal.            |
//+------------------------------------------------------------------+
void RefreshShadowMirror()
{
   string gvName = StringFormat("HB_Shadow_%I64d_Mirror", g_magic);
   if(GlobalVariableCheck(gvName))
   {
      double gv = 0.0;
      if(GlobalVariableGet(gvName, gv))
      {
         bool newMirror = (gv != 0.0);
         if(newMirror != g_shadowMirror)
         {
            g_shadowMirror = newMirror;
            PrintFormat("🎭 SHADOW Mirror toggle via GlobalVariable: %s",
                        (newMirror ? "ON (paper+real)" : "OFF (paper-only)"));
         }
      }
   }
}

//+------------------------------------------------------------------+
//| P3 v1.27: Publish shadow state ke GlobalVariable untuk panel      |
//|   indikator baca (tab Shadow). Refresh setiap InpShadowRefreshTick.|
//+------------------------------------------------------------------+
void PublishShadowGV()
{
   if(InpShadowRefreshTick <= 0) return;
   g_shadowRefreshCounter++;
   if(g_shadowRefreshCounter < InpShadowRefreshTick) return;
   g_shadowRefreshCounter = 0;
   string base = StringFormat("HB_Shadow_%I64d", g_magic);
   GlobalVariableSet(base + "_PnL",          g_shadowPnL);
   GlobalVariableSet(base + "_TradeId",      (double)g_shadowTradeId);
   GlobalVariableSet(base + "_Wins",         (double)g_shadowTradeWins);
   GlobalVariableSet(base + "_Losses",      (double)g_shadowTradeLosses);
   GlobalVariableSet(base + "_GrossProfit",  g_shadowGrossProfit);
   GlobalVariableSet(base + "_GrossLoss",   g_shadowGrossLoss);
   GlobalVariableSet(base + "_LastEntry",   (double)g_shadowLastEntryTime);
   GlobalVariableSet(base + "_LastExit",    (double)g_shadowLastExitTime);
   GlobalVariableSet(base + "_InPos",       (double)((g_inSellPos || g_inBuyPos) ? 1 : 0));
   GlobalVariableSet(base + "_Mirror",      g_shadowMirror ? 1.0 : 0.0);
   //--- v1.33: marker chart-id → magic untuk auto-discovery IND. IND baca
   //    GV ini via ChartID() sendiri → exact match, nol ambiguitas multi-EA.
   //    Sebelumnya IND butuh InpShadowMagic manual (default 0 → placeholder
   //    "Set InpShadowMagic..." tampil terus walau EA aktif → panel timpa).
   string gvMarker = StringFormat("HB_Shadow_EA_ChartID_%I64d", (long)ChartID());
   GlobalVariableSet(gvMarker, (double)g_magic);
}

//+------------------------------------------------------------------+
//| P3 v1.27: Save shadow state ke file (text KEY|VALUE, konsisten   |
//|   dengan SaveState recovery). Dipanggil di OnDeinit + entry/exit. |
//+------------------------------------------------------------------+
void SaveShadowState()
{
   if(g_shadowStateFile == "") return;
   //--- P3 v1.27 fix: konsisten FILE_COMMON dgn shadow CSV (line 1651, 2546, 2594)
   int sflags = FILE_WRITE | FILE_TXT | FILE_ANSI;
   if(InpAggUseCommonFolder) sflags |= FILE_COMMON;
   int h = FileOpen(g_shadowStateFile, sflags);
   if(h == INVALID_HANDLE) return;
   FileWriteString(h, StringFormat("HBSHADOW|%d|%I64d\n", HB_SHADOW_STATE_VERSION, g_magic));
   FileWriteString(h, StringFormat("TRADEID|%I64u\n",       g_shadowTradeId));
   FileWriteString(h, StringFormat("PNL|%.2f\n",           g_shadowPnL));
   FileWriteString(h, StringFormat("WINS|%d\n",            g_shadowTradeWins));
   FileWriteString(h, StringFormat("LOSSES|%d\n",          g_shadowTradeLosses));
   FileWriteString(h, StringFormat("GROSSPROFIT|%.2f\n",   g_shadowGrossProfit));
   FileWriteString(h, StringFormat("GROSSLOSS|%.2f\n",     g_shadowGrossLoss));
   FileWriteString(h, StringFormat("LASTENTRY|%I64u\n",    (ulong)g_shadowLastEntryTime));
   FileWriteString(h, StringFormat("LASTEXIT|%I64u\n",     (ulong)g_shadowLastExitTime));
   FileWriteString(h, StringFormat("ENTRYSIDE|%d\n",        g_shadowEntrySide));
   FileWriteString(h, StringFormat("ENTRYPRICE|%.5f\n",     g_shadowEntryPriceMain));
   FileWriteString(h, StringFormat("ENTRYLOT|%.2f\n",       g_shadowEntryLotMain));
   FileWriteString(h, StringFormat("INSELLPOS|%d\n",        g_inSellPos ? 1 : 0));
   FileWriteString(h, StringFormat("INBUYPOS|%d\n",         g_inBuyPos  ? 1 : 0));
   FileWriteString(h, StringFormat("MIRROR|%d\n",           g_shadowMirror ? 1 : 0));
   FileWriteString(h, StringFormat("SAVEDMS|%I64u\n",       GetTickCount64()));
   FileClose(h);
}

//+------------------------------------------------------------------+
//| P3 v1.27: Load shadow state dari file. Dipanggil di OnInit.       |
//|   Bila file korup / version mismatch / magic mismatch: start     |
//|   fresh dengan warning log (fail-safe, jangan crash).             |
//+------------------------------------------------------------------+
bool LoadShadowState()
{
   if(g_shadowStateFile == "") return false;
   //--- P3 v1.27 fix: konsisten FILE_COMMON dgn shadow CSV (line 1651, 2546, 2594)
   int lflags = FILE_COMMON;
   if(!InpAggUseCommonFolder) lflags = 0;
   if(!FileIsExist(g_shadowStateFile, lflags))
   {
      //--- v1.28 audit fix: jangan silent-fail. Kasus file hilang (folder
      //    mismatch, first run, atau dihapus manual) sebelumnya tidak
      //    terlihat di log — operator tidak tahu kenapa state tidak restore.
      PrintFormat("ℹ️ SHADOW state file tidak ditemukan: %s (folder=%s) — starting fresh",
                  g_shadowStateFile, (InpAggUseCommonFolder ? "Common" : "Local"));
      return false;
   }
   int h = FileOpen(g_shadowStateFile, FILE_READ | FILE_TXT | FILE_ANSI | lflags);
   if(h == INVALID_HANDLE) return false;
   string content = "";
   while(!FileIsEnding(h))
      content += FileReadString(h) + "\n";
   FileClose(h);

   string lines[];
   int n = StringSplit(content, '\n', lines);
   if(n < 2)
   {
      PrintFormat("⚠️ SHADOW state file corrupt (empty/short): %s — starting fresh", g_shadowStateFile);
      return false;
   }
   string hdr[];
   int hn = StringSplit(lines[0], '|', hdr);
   if(hn < 3 || hdr[0] != "HBSHADOW")
   {
      PrintFormat("⚠️ SHADOW state file corrupt (bad header): %s — starting fresh", g_shadowStateFile);
      return false;
   }
   int ver = (int)StringToInteger(hdr[1]);
   //--- v1.36 Bug2 fix: terima v1 (tanpa INSELLPOS/INBUYPOS) maupun v2.
   //    Menolak v1 = data statistik shadow lama hilang (tidak boleh).
   if(ver < 1 || ver > HB_SHADOW_STATE_VERSION)
   {
      PrintFormat("⚠️ SHADOW state file version mismatch (%d vs %d): %s — starting fresh",
                  ver, HB_SHADOW_STATE_VERSION, g_shadowStateFile);
      return false;
   }
   long fileMagic = (long)StringToInteger(hdr[2]);
   if(fileMagic != g_magic)
   {
      PrintFormat("⚠️ SHADOW state file magic mismatch (%I64d vs %I64d): %s — starting fresh",
                  fileMagic, g_magic, g_shadowStateFile);
      return false;
   }

   //--- Parse KEY|VALUE lines
   ulong  rTradeId = 0;
   double rPnL = 0.0;
   int    rWins = 0, rLosses = 0, rEntrySide = 0, rMirror = 0, rInSell = 0, rInBuy = 0;
   double rGrossProfit = 0.0, rGrossLoss = 0.0, rEntryPrice = 0.0, rEntryLot = 0.0;
   ulong  rLastEntry = 0, rLastExit = 0;
   for(int i = 1; i < n; i++)
   {
      string parts[];
      int pn = StringSplit(lines[i], '|', parts);
      if(pn < 2) continue;
      string key = parts[0], val = parts[1];
      if(key == "TRADEID")         rTradeId     = (ulong)StringToInteger(val);
      else if(key == "PNL")       rPnL         = StringToDouble(val);
      else if(key == "WINS")       rWins        = (int)StringToInteger(val);
      else if(key == "LOSSES")     rLosses      = (int)StringToInteger(val);
      else if(key == "GROSSPROFIT") rGrossProfit = StringToDouble(val);
      else if(key == "GROSSLOSS")  rGrossLoss   = StringToDouble(val);
      else if(key == "LASTENTRY")  rLastEntry   = (ulong)StringToInteger(val);
      else if(key == "LASTEXIT")   rLastExit    = (ulong)StringToInteger(val);
      else if(key == "ENTRYSIDE")  rEntrySide   = (int)StringToInteger(val);
      else if(key == "ENTRYPRICE") rEntryPrice  = StringToDouble(val);
      else if(key == "ENTRYLOT")   rEntryLot    = StringToDouble(val);
      else if(key == "INSELLPOS")  rInSell      = (int)StringToInteger(val);
      else if(key == "INBUYPOS")   rInBuy       = (int)StringToInteger(val);
      else if(key == "MIRROR")     rMirror      = (int)StringToInteger(val);
   }

   g_shadowTradeId        = rTradeId;
   g_shadowPnL            = rPnL;
   g_shadowTradeWins      = rWins;
   g_shadowTradeLosses    = rLosses;
   g_shadowGrossProfit    = rGrossProfit;
   g_shadowGrossLoss      = rGrossLoss;
   g_shadowLastEntryTime  = (datetime)rLastEntry;
   g_shadowLastExitTime   = (datetime)rLastExit;
   g_shadowEntrySide      = rEntrySide;
   g_shadowEntryPriceMain = rEntryPrice;
   g_shadowEntryLotMain   = rEntryLot;
   //--- v1.36 Bug2 fix: restore FSM position state agar posisi shadow yang
   //    open saat restart tidak kehilangan P/L tracking (entry price tidak
   //    di-overwrite oleh entry baru). File v2 simpan field eksplisit; file
   //    v1 (tanpa field) di-infer dari ENTRYSIDE.
   bool hadFs = (rInSell != 0 || rInBuy != 0);
   if(hadFs) { g_inSellPos = (rInSell != 0); g_inBuyPos = (rInBuy != 0); }
   else      { g_inSellPos = (g_shadowEntrySide == 1);
               g_inBuyPos  = (g_shadowEntrySide == 2); }
   //--- Mirror: hanya restore bila konsisten dengan input (input bisa override)
   if(InpShadowMirror) g_shadowMirror = true;
   else                g_shadowMirror = (rMirror != 0);
   PrintFormat("🎭 SHADOW state restored | trades=%I64u P/L=%.2f W=%d L=%d | entrySide=%d | FSM inSell=%d inBuy=%d",
               g_shadowTradeId, g_shadowPnL, g_shadowTradeWins, g_shadowTradeLosses,
               g_shadowEntrySide, (g_inSellPos ? 1 : 0), (g_inBuyPos ? 1 : 0));
   return true;
}

//+------------------------------------------------------------------+
//| ONTRADE — log retcode non-sukses                                 |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type != TRADE_TRANSACTION_REQUEST) return;
   //--- v1.28: 10036 (POSITION_CLOSED) = request close ganda saat posisi sudah
   //    tertutup — benign, jangan spam warning (terlihat di log produksi LOCAL)
   if(result.retcode != TRADE_RETCODE_DONE && result.retcode != TRADE_RETCODE_PLACED
      && result.retcode != TRADE_RETCODE_DONE_PARTIAL
      && result.retcode != TRADE_RETCODE_POSITION_CLOSED)
   {
      PrintFormat("⚠️ OnTradeTransaction retcode=%u | deal=%I64u | order=%I64u",
                  result.retcode, result.deal, result.order);
   }
}
//+------------------------------------------------------------------+


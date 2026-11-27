//+------------------------------------------------------------------+
//|                                              HybridBasis_Ind.mq5 |
//|                                       Copyright 2026, Agus Paijo |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright   "Copyright 2026, Agus Paijo"
#property link        "https://wa.me/6287751115999"
#property version     "2.12"
#property description "Hybrid Basis: LOCAL (1 broker) / PIPE (2 broker)."
#property strict
#property indicator_separate_window
#property indicator_buffers 5
#property indicator_plots   4

//--- Plot 1: Basis (warna)
#property indicator_type1   DRAW_COLOR_LINE
#property indicator_color1  clrLimeGreen, clrCrimson
#property indicator_width1  2
#property indicator_label1  "Basis"
//--- Plot 2: MA Basis
#property indicator_type2   DRAW_LINE
#property indicator_color2  clrYellow
#property indicator_width2  1
#property indicator_label2  "MA Basis"
//--- Plot 3: Resistance (band atas)
#property indicator_type3   DRAW_LINE
#property indicator_color3  clrDodgerBlue
#property indicator_width3  1
#property indicator_style3  STYLE_DOT
#property indicator_label3  "Resistance"
//--- Plot 4: Support (band bawah)
#property indicator_type4   DRAW_LINE
#property indicator_color4  clrMagenta
#property indicator_width4  1
#property indicator_style4  STYLE_DOT
#property indicator_label4  "Support"

//====================================================================
// WIN32 IMPORTS (PIPE mode only)
//====================================================================
#import "kernel32.dll"
long CreateNamedPipeW(string lpName, uint dwOpenMode, uint dwPipeMode,
                      uint nMaxInstances, uint nOutBufferSize, uint nInBufferSize,
                      uint nDefaultTimeOut, long lpSecurityAttributes);
bool ConnectNamedPipe(long hNamedPipe, long lpOverlapped);
bool DisconnectNamedPipe(long hNamedPipe);
bool CloseHandle(long hObject);
uint WaitNamedPipeW(string lpNamedPipeName, uint nTimeOut);
long CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
                 long lpSecurityAttributes, uint dwCreationDisposition,
                 uint dwFlagsAndAttributes, long hTemplateFile);
bool ReadFile(long hFile, uchar &lpBuffer[], uint nNumberOfBytesToRead,
              uint &lpNumberOfBytesRead, long lpOverlapped);
bool WriteFile(long hFile, uchar &lpBuffer[], uint nNumberOfBytesToWrite,
               uint &lpNumberOfBytesWritten, long lpOverlapped);
bool PeekNamedPipe(long hNamedPipe, uchar &lpBuffer[], uint nBufferSize,
                   uint &lpBytesRead, uint &lpTotalBytesAvail, uint &lpBytesLeftThisMessage);
#import
#import "ntdll.dll"
int RtlGetLastWin32Error();
#import

//====================================================================
// CONSTANTS
//====================================================================
#define FH_PIPE_PREFIX             "\\\\.\\pipe\\MQL5_HybridBasis_"
#define PIPE_ACCESS_DUPLEX         0x00000003
#define PIPE_TYPE_BYTE             0x00000000
#define PIPE_READMODE_BYTE         0x00000000
#define PIPE_NOWAIT                0x00000001
#define GENERIC_READ               0x80000000
#define GENERIC_WRITE              0x40000000
#define OPEN_EXISTING              3
#define INVALID_HANDLE_VALUE       (-1)
#define FH_PIPE_MAGIC              0x48424153
#define FH_PIPE_VERSION            3
#define FH_MSG_DATA                10
#define MIN_QUANTILE_SAMPLES       20
#define FH_HEADER_SIZE             28
#define FH_MAX_PACKET              512
#define FH_MAX_RX_BUFFER           4096
#define SRV_RECREATE_US            500000ULL
#define CLI_RETRY_US               100000ULL
#define LOOP_MIN_INTERVAL_US       10000ULL
#define SEND_MIN_INTERVAL_US       1000ULL
#define SEND_HEARTBEAT_US          250000ULL
#define GAP_LOG_INTERVAL_MS        60000ULL

//+------------------------------------------------------------------+
//| EXPIRED DATE PROTECTION                                          |
//+------------------------------------------------------------------+
#define EXPIRED_DATE_STRING  "2026.12.31 23:59"

//+------------------------------------------------------------------+
//| ENUMERASI & INPUT                                                |
//+------------------------------------------------------------------+
enum ENUM_DATA_SOURCE { DATA_LOCAL = 0, DATA_PIPE = 1 };
enum ENUM_BASIS_SIDE  { SIDE_MAIN = 0, SIDE_OVERLAY = 1 };

enum ENUM_PRICE_MODE {
   PRICE_MID                  = 0,
   PRICE_MAIN_BID_OVERLAY_ASK = 3,
   PRICE_MAIN_ASK_OVERLAY_BID = 4
};

enum ENUM_PANEL_TARGET { PANEL_MAIN = 0, PANEL_WINDOW = 1, PANEL_BOTH = 2 };
enum ENUM_RENDER_MODE  { RENDER_PLOT = 0, RENDER_OBJECT = 1, RENDER_BOTH = 2 };
enum ENUM_BAND_METHOD  { BAND_ASYMMETRIC = 0, BAND_ADAPTIVE = 1, BAND_QUANTILE = 2 };
enum ENUM_ADAPTIVE_DIR { ADAPTIVE_WIDEN = 0, ADAPTIVE_TIGHTEN = 1 };

input group "===== SUMBER DATA ====="
input ENUM_DATA_SOURCE InpDataSource     = DATA_LOCAL;
input string           InpMainSymbol      = "";
input string           InpOverlaySymbol   = "";

input group "===== KONEKSI 2 BROKER (PIPE mode) ====="
input string           InpSyncKey         = "KeyInd";
input ENUM_BASIS_SIDE  InpMySide          = SIDE_MAIN;
input int              InpMaxDataDelay    = 5;
input int              InpMaxTickAgeSec   = 0;
input int              InpClockSkewTolSec = 3600;
input int              InpMaxTickDeltaMs  = 0;

input group "===== PANEL & METRIK ====="
input bool             InpShowPanel       = true;
input ENUM_PANEL_TARGET InpPanelTarget    = PANEL_MAIN;
input int              InpFontSize        = 12;
input int              InpPanelX          = 15;
input int              InpPanelY          = 80;
input color            InpColorContango   = clrLimeGreen;
input color            InpColorBackwardation = clrRed;
input color            InpMAColor         = clrYellow;
input color            InpResistanceColor = clrDodgerBlue;
input color            InpSupportColor    = clrMagenta;

input group "===== RENDER GRAFIK BASIS ====="
input ENUM_RENDER_MODE InpRenderMode      = RENDER_PLOT;
input int              InpLineWidth       = 2;
input int              InpChartSampleSec  = 1;
input int              InpMaxSamples      = 900;

input group "===== PERHITUNGAN BASIS ====="
input ENUM_PRICE_MODE  InpPriceMode       = PRICE_MID;
input bool             InpUsePercentage   = false;
input int              InpMAPeriod        = 120;
input int              InpMinValidSamples = 0;

input group "===== METODE BAND ====="
input ENUM_BAND_METHOD InpBandMethod      = BAND_ASYMMETRIC;

input group "===== ASYMMETRIC BAND ====="
input double           InpBandMultiplier  = 2.0;

input group "===== ADAPTIVE BAND ====="
input double           InpAdaptiveBeta    = 0.5;
input double           InpAdaptiveKMin    = 1.0;
input double           InpAdaptiveKMax    = 3.0;
input int              InpVolFastPeriod   = 10;
input int              InpVolSlowPeriod   = 50;
input ENUM_ADAPTIVE_DIR InpAdaptiveDir    = ADAPTIVE_WIDEN;

input group "===== QUANTILE BAND ====="
input int              InpQuantileWindow  = 120;
input double           InpUpperQuantile   = 0.95;
input double           InpLowerQuantile   = 0.05;

input group "===== HISTORY LOCAL ====="
input bool             InpFillLocalHistory = true;
input int              InpHistoryBars      = 0;

input group "===== SINYAL MEAN REVERSION ====="
input bool             InpEnableSignals    = true;
input int              InpPipeWarmupBars   = 120;
input int              InpConfirmationBars = 1;
input int              InpArmedExpiryBars  = 0;
input int              InpCooldownBars     = 3;
input bool             InpLogSignals       = false;
input bool             InpShowSignalPanel  = true;

input group "===== SHADOW PANEL (v2.10) ====="
// v2.10: tampilkan tab Shadow (baca GlobalVariable dari EA v1.27+)
// EA v1.27+ auto-pass g_magic ke sini via iCustom — operator tidak perlu set manual
input bool             InpShowShadowPanel = true;
input long             InpShadowMagic     = 0;

//+------------------------------------------------------------------+
//| STRUKTUR PACKET                                                  |
//+------------------------------------------------------------------+
struct BasisData {
   uint   sequence;
   double bid;
   double ask;
   long   local_tick;
   long   market_tick_msc;
   long   login;
   int    side;
   int    digits;
   uchar  symbol[24];
   uchar  broker[32];
   uchar  currency[8];
};

//+------------------------------------------------------------------+
//| BUFFER PLOT                                                      |
//+------------------------------------------------------------------+
double BasisBuffer[];
double ColorBuffer[];
double MABuffer[];
double UpperBandBuffer[];
double LowerBandBuffer[];

//+------------------------------------------------------------------+
//| STATE GLOBAL                                                     |
//+------------------------------------------------------------------+
string g_srvPipeName = "";
string g_cliPipeName = "";
long   g_srvHandle   = INVALID_HANDLE_VALUE;
bool   g_srvConnected = false;
//--- v2.11: set true saat CreateServerPipeCore dapat PIPE_BUSY (231) — pipe
//    dgn nama sama sudah dipakai instance IND lain (mis. iCustom EA). Hentikan
//    retry loop di HousekeepingServer supaya tidak spam log + burn CPU.
bool   g_srvPipeBusy  = false;
long   g_cliHandle   = INVALID_HANDLE_VALUE;
ulong  g_lastSrvCreateUs  = 0;
ulong  g_lastCliAttemptUs = 0;
int    g_dataSize    = 0;
uchar  g_rxBuffer[];
int    g_rxSize = 0;
BasisData g_remoteLatest;
bool      g_haveRemote  = false;
BasisData g_remote;
bool      g_remoteFresh = false;
uint      g_writeSequence = 0;

string   g_peerExpectedSymbol = "";
bool     g_peerSeqInit        = false;
uint     g_peerLastSeq        = 0;
uint     g_peerGapCount       = 0;
uint     g_peerGapEvents      = 0;
uint     g_gapWinLost         = 0;
uint     g_gapWinEvents       = 0;
ulong    g_lastGapLogMs       = 0;
uint     g_lastRxSeq          = 0;

int      g_fillAttempts       = 0;
bool     g_fillSucceeded      = false;
ulong    g_lastFillAttemptMs  = 0;

enum ENUM_HIST_STATUS { HIST_LIVEONLY=-1, HIST_LOADING=0, HIST_PARTIAL=1, HIST_READY=2 };
ENUM_HIST_STATUS g_histStatus = HIST_LIVEONLY;
int   g_histFilled  = 0;
int   g_histNeed    = 0;

string   g_localSymbol  = "";
int      g_localDigits  = 2;
string   g_localBroker  = "";
string   g_localCcy     = "";
long     g_localLogin   = 0;

string   g_overlaySymbol = "";
int      g_overlayDigits = 2;

string   g_prefix       = "";
datetime g_lastPanelUpdate = 0;
int      g_dispDigits   = 2;

double   g_lastBasis      = 0.0;
double   g_lastMainP      = 0.0;
double   g_lastOverlayP   = 0.0;
bool     g_lastBasisValid = false;

double   g_closedMainP      = 0.0;
double   g_closedOverlayP   = 0.0;
datetime g_closedBarTime     = 0;

int      g_firstLiveIndex = -1;
int      g_mPeriod        = 0;

int      g_effQuantileWindow = 120;
int      g_effVolFastPeriod  = 10;
int      g_effVolSlowPeriod  = 50;
double   g_effUpperQuantile  = 0.95;
double   g_effLowerQuantile  = 0.05;
int      g_effCooldownBars   = 3;
int      g_effConfirmationBars = 1;
int      g_effMinValidSamples = 0;

//--- state display band per metode (Q-numbers / K efektif)
double   g_lastEdgeUp        = EMPTY_VALUE;   // residu band atas terakhir (satuan basis)
double   g_lastEdgeDn        = EMPTY_VALUE;   // residu band bawah terakhir (satuan basis)
double   g_lastAdaptK        = 0.0;           // K efektif terakhir (BAND_ADAPTIVE)

int      g_cap    = 0;
double   g_bRing[];
double   g_maRing[];
double   g_upRing[];
double   g_dnRing[];
datetime g_tRing[];
bool     g_maValid[];
bool     g_bValid[];
ulong    g_sampleSeq = 0;

bool     g_signalReady         = false;
int      g_barsElapsed         = 0;
datetime g_lastBarTime         = 0;
datetime g_lastClosedBarTime   = 0;

bool     g_armedSell           = false;
datetime g_armedSellBarTime    = 0;
int      g_armedSellBarsAgo    = 0;
bool     g_inSellPos           = false;
double   g_lastSellUpper       = 0.0;
bool     g_armedSellExpired    = false;

bool     g_armedBuy            = false;
datetime g_armedBuyBarTime     = 0;
int      g_armedBuyBarsAgo     = 0;
bool     g_inBuyPos            = false;
double   g_lastBuyLower        = 0.0;
bool     g_armedBuyExpired     = false;

int      g_cooldownBarsLeft    = 0;
datetime g_cooldownStartedBar  = 0;

datetime g_lastSignalBarTime   = 0;
string   g_lastSignalText      = "";
color    g_lastSignalColor     = clrSilver;
string   g_armedText           = "";
color    g_armedColor          = clrSilver;

//--- v2.11: throttle log "GV belum tersedia" — log sekali, lalu diam sampai
//    GV muncul (transisi absent→present), bukan tiap OnInit/refresh indikator
//--- v2.11: throttle log "GV belum tersedia" — log paling sering sekali per
//    60 detik per instance (time-based, robust terhadap re-init & multi-instance).
//    Sebelumnya pakai boolean flag — tapi 5 instance/re-init = 5 log dalam 8 detik.
bool     g_shadowGvPresent      = false;
datetime g_lastGvAbsentLog       = 0;

//+------------------------------------------------------------------+
//| Win32 error code → string (v2.11: paritas dgn EA untuk diagnostik)|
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
//| BYTE HELPERS                                                     |
//+------------------------------------------------------------------+
void PutUShort(uchar &buffer[], int offset, ushort value)
{
   buffer[offset + 0] = (uchar)(value & 0xFF);
   buffer[offset + 1] = (uchar)((value >> 8) & 0xFF);
}
ushort GetUShort(const uchar &buffer[], int offset)
{
   return (ushort)(((uint)buffer[offset]) | ((uint)buffer[offset+1] << 8));
}
void PutUInt(uchar &buffer[], int offset, uint value)
{
   buffer[offset + 0] = (uchar)(value & 0xFF);
   buffer[offset + 1] = (uchar)((value >> 8)  & 0xFF);
   buffer[offset + 2] = (uchar)((value >> 16) & 0xFF);
   buffer[offset + 3] = (uchar)((value >> 24) & 0xFF);
}
uint GetUInt(const uchar &buffer[], int offset)
{
   return ((uint)buffer[offset])       | ((uint)buffer[offset+1] << 8) |
          ((uint)buffer[offset+2] << 16) | ((uint)buffer[offset+3] << 24);
}
void PutULong(uchar &buffer[], int offset, ulong value)
{
   buffer[offset + 0] = (uchar)((value      ) & 0xFF);
   buffer[offset + 1] = (uchar)((value >>  8) & 0xFF);
   buffer[offset + 2] = (uchar)((value >> 16) & 0xFF);
   buffer[offset + 3] = (uchar)((value >> 24) & 0xFF);
   buffer[offset + 4] = (uchar)((value >> 32) & 0xFF);
   buffer[offset + 5] = (uchar)((value >> 40) & 0xFF);
   buffer[offset + 6] = (uchar)((value >> 48) & 0xFF);
   buffer[offset + 7] = (uchar)((value >> 56) & 0xFF);
}
ulong GetULong(const uchar &buffer[], int offset)
{
   return ((ulong)buffer[offset])       | ((ulong)buffer[offset+1] <<  8) |
          ((ulong)buffer[offset+2] << 16) | ((ulong)buffer[offset+3] << 24) |
          ((ulong)buffer[offset+4] << 32) | ((ulong)buffer[offset+5] << 40) |
          ((ulong)buffer[offset+6] << 48) | ((ulong)buffer[offset+7] << 56);
}

//+------------------------------------------------------------------+
//| STRING <-> FIXED UCHAR                                           |
//+------------------------------------------------------------------+
void SetFixedStr(uchar &dst[], string s)
{
   int cap = ArraySize(dst);
   ArrayInitialize(dst, 0);
   int len = MathMin(StringLen(s), cap - 1);
   for(int i = 0; i < len; i++)
      dst[i] = (uchar)StringGetCharacter(s, i);
}
string GetFixedStr(const uchar &src[])
{
   int n = 0;
   while(n < ArraySize(src) && src[n] != 0) n++;
   ushort codes[];
   ArrayResize(codes, n);
   for(int i = 0; i < n; i++) codes[i] = (ushort)src[i];
   return ShortArrayToString(codes, 0, n);
}

//+------------------------------------------------------------------+
//| PIPE TRANSPORT                                                   |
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
         //--- v2.11: Win32Err=231 (PIPE_BUSY) = pipe dgn nama sama sudah ada
         //    (indikator lain dgn SyncKey identik). Petunjuk konfigurasi jelas.
         if(err == 231)
         {
            g_srvPipeBusy = true;  // hentikan retry loop di HousekeepingServer
            PrintFormat("PIPE TX: CreateNamedPipeW GAGAL | %s | Win32Err=%d (%s) — pipe name collision: indikator/EA lain dgn SyncKey '%s' sudah buat pipe ini. Gunakan SyncKey unik per chart-pair.",
                        g_srvPipeName, err, Win32ErrorText(err), InpSyncKey);
         }
         else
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
      //--- v2.11: bila pipe sibuk (collision dgn instance IND lain), hentikan retry.
      //    Instance pertama (yang menang CreateNamedPipeW) akan jadi server.
      //    Instance ini cukup jadi client ke pipe peer — pipe TX lokal tidak perlu.
      if(g_srvPipeBusy) return;
      ulong nowUs = GetMicrosecondCount();
      if(g_lastSrvCreateUs == 0 || (nowUs - g_lastSrvCreateUs) >= SRV_RECREATE_US)
      {
         g_lastSrvCreateUs = nowUs;
         if(!CreateServerPipeCore(false))
         {
            //--- v2.11: PIPE_BUSY (231) → tandai supaya tidak retry. Log throttle
            //    10 detik di CreateServerPipeCore sendiri (verbose=false di sini).
            static ulong lastSrvErrWarnUs = 0;
            if(nowUs - lastSrvErrWarnUs >= 10000000ULL)
            {
               int err = RtlGetLastWin32Error();
               if(err == 231) g_srvPipeBusy = true;
               PrintFormat("PIPE TX: pipe server belum bisa dibuat | %s | Win32Err=%d (%s)%s",
                           g_srvPipeName, err, Win32ErrorText(err),
                           (err == 231 ? " — berhenti retry (pipe dipakai instance lain)" : ""));
               lastSrvErrWarnUs = nowUs;
            }
         }
      }
      return;
   }
   if(g_srvConnected) return;
   ConnectNamedPipe(g_srvHandle, 0);
   uchar dummy[1];
   uint bytesRead = 0, totalAvailable = 0, bytesLeft = 0;
   if(PeekNamedPipe(g_srvHandle, dummy, 0, bytesRead, totalAvailable, bytesLeft))
   {
      g_srvConnected = true;
      PrintFormat("PIPE TX: CONNECTED | %s", g_srvPipeName);
   }
}
void HousekeepingClient()
{
   if(g_cliHandle != INVALID_HANDLE_VALUE) return;
   ulong nowUs = GetMicrosecondCount();
   if(g_lastCliAttemptUs > 0 && (nowUs - g_lastCliAttemptUs) < CLI_RETRY_US) return;
   g_lastCliAttemptUs = nowUs;
   long handle = CreateFileW(g_cliPipeName, GENERIC_READ | GENERIC_WRITE, 0, 0,
                             OPEN_EXISTING, 0, 0);
   if(handle == INVALID_HANDLE_VALUE)
   {
      int busyErr = RtlGetLastWin32Error();
      if(busyErr == 231)
      {
         WaitNamedPipeW(g_cliPipeName, 250);
         handle = CreateFileW(g_cliPipeName, GENERIC_READ | GENERIC_WRITE, 0, 0,
                              OPEN_EXISTING, 0, 0);
      }
      if(handle == INVALID_HANDLE_VALUE) return;
   }
   g_cliHandle = handle;
   PrintFormat("PIPE RX: CONNECTED | %s | Handle=%I64d", g_cliPipeName, handle);
}
bool WriteAll(uchar &source[], int sourceSize)
{
   if(g_srvHandle == INVALID_HANDLE_VALUE || !g_srvConnected) return false;
   if(g_srvPipeBusy) return false;  // v2.11: collision — kita bukan server, skip write
   if(sourceSize <= 0) return false;
   uint written = 0;
   if(WriteFile(g_srvHandle, source, (uint)sourceSize, written, 0) &&
      written == (uint)sourceSize)
      return true;
   int err = RtlGetLastWin32Error();
   //--- v2.11: paritas dgn EA — sertakan Win32Err + string.
   //    PIPE_CLOSING (232) & BROKEN_PIPE (109) = peer disconnect — benign,
   //    terjadi saat peer restart. Log + reset state, tidak spam.
   PrintFormat("PIPE TX: WRITE FAILED | Expected=%d Written=%u | Win32Err=%d (%s)",
               sourceSize, written, err, Win32ErrorText(err));
   CloseServerPipe();
   g_lastSrvCreateUs = 0;
   return false;
}

//+------------------------------------------------------------------+
//| RX BUFFER                                                        |
//+------------------------------------------------------------------+
void AppendRx(const uchar &data[], int count)
{
   if(count <= 0) return;
   int oldSize = g_rxSize;
   if(oldSize + count > FH_MAX_RX_BUFFER)
   {
      ArrayResize(g_rxBuffer, 0);
      g_rxSize = 0;
      oldSize = 0;
   }
   ArrayResize(g_rxBuffer, oldSize + count);
   for(int i = 0; i < count; i++)
      g_rxBuffer[oldSize + i] = data[i];
   g_rxSize = oldSize + count;
}
void RemoveRxPrefix(int count)
{
   if(count <= 0) return;
   if(count >= g_rxSize)
   {
      ArrayResize(g_rxBuffer, 0);
      g_rxSize = 0;
      return;
   }
   int remaining = g_rxSize - count;
   for(int i = 0; i < remaining; i++)
      g_rxBuffer[i] = g_rxBuffer[count + i];
   ArrayResize(g_rxBuffer, remaining);
   g_rxSize = remaining;
}
void ProcessRxBuffer()
{
   while(g_rxSize >= FH_HEADER_SIZE)
   {
      if(GetUInt(g_rxBuffer, 0) != FH_PIPE_MAGIC)
      {
         RemoveRxPrefix(1);
         continue;
      }
      ushort peerVersion = GetUShort(g_rxBuffer, 4);
      if(peerVersion != FH_PIPE_VERSION)
      {
         static ulong lastVerWarnMs = 0;
         ulong nowMs = GetTickCount64();
         if(nowMs - lastVerWarnMs > 10000)
         {
            PrintFormat("⚠️ PIPE RX: versi packet peer %u != %d", peerVersion, FH_PIPE_VERSION);
            lastVerWarnMs = nowMs;
         }
         RemoveRxPrefix(1);
         continue;
      }
      ushort msgType     = GetUShort(g_rxBuffer, 6);
      uint   payloadSize = GetUInt(g_rxBuffer, 8);
      if(payloadSize > FH_MAX_PACKET)
      {
         RemoveRxPrefix(1);
         continue;
      }
      int totalPacketSize = FH_HEADER_SIZE + (int)payloadSize;
      if(g_rxSize < totalPacketSize) return;
      if(msgType == FH_MSG_DATA)
      {
         if(payloadSize != (uint)g_dataSize)
         {
            RemoveRxPrefix(1);
            continue;
         }
         uchar payload[];
         ArrayResize(payload, (int)payloadSize);
         for(int i = 0; i < (int)payloadSize; i++)
            payload[i] = g_rxBuffer[FH_HEADER_SIZE + i];
         ulong headerSeq = GetULong(g_rxBuffer, 12);
         ulong headerTickMsc = GetULong(g_rxBuffer, 20);
         RemoveRxPrefix(totalPacketSize);
         BasisData d;
         if(CharArrayToStruct(d, payload, 0))
         {
            if((ulong)d.sequence != headerSeq) continue;
            if((ulong)d.market_tick_msc != headerTickMsc) continue;
            TrackPeerSequence(d.sequence);
            g_remoteLatest = d;
            g_haveRemote   = true;
         }
         continue;
      }
      RemoveRxPrefix(totalPacketSize);
      continue;
   }
}
void DrainClientPipe()
{
   if(g_cliHandle == INVALID_HANDLE_VALUE) return;
   for(int round = 0; round < 8; round++)
   {
      uchar peekBuffer[1];
      uint bytesRead = 0, totalAvailable = 0, bytesLeft = 0;
      if(!PeekNamedPipe(g_cliHandle, peekBuffer, 0, bytesRead, totalAvailable, bytesLeft))
      {
         CloseClientHandle();
         return;
      }
      if(totalAvailable == 0) return;
      uint toRead = totalAvailable;
      if(toRead > FH_MAX_PACKET) toRead = FH_MAX_PACKET;
      uchar readBuffer[];
      ArrayResize(readBuffer, (int)toRead);
      uint actualRead = 0;
      if(!ReadFile(g_cliHandle, readBuffer, toRead, actualRead, 0))
      {
         CloseClientHandle();
         return;
      }
      if(actualRead == 0) return;
      AppendRx(readBuffer, (int)actualRead);
      ProcessRxBuffer();
   }
}

//+------------------------------------------------------------------+
//| PRICE ABSTRACTION                                                |
//+------------------------------------------------------------------+
double MainPriceFrom(double bid, double ask)
{
   switch(InpPriceMode)
   {
      case PRICE_MAIN_BID_OVERLAY_ASK:  return bid;
      case PRICE_MAIN_ASK_OVERLAY_BID:  return ask;
      default:                          return (bid + ask) / 2.0;
   }
}
double OverlayPriceFrom(double bid, double ask)
{
   switch(InpPriceMode)
   {
      case PRICE_MAIN_BID_OVERLAY_ASK:  return ask;
      case PRICE_MAIN_ASK_OVERLAY_BID:  return bid;
      default:                          return (bid + ask) / 2.0;
   }
}
bool PriceModeAllowsEntry(bool isSellSide)
{
   switch(InpPriceMode)
   {
      case PRICE_MAIN_BID_OVERLAY_ASK:  return !isSellSide;
      case PRICE_MAIN_ASK_OVERLAY_BID:  return isSellSide;
      default:                          return true;
   }
}

bool GetPrices(double &mainBid, double &mainAsk, double &overlayBid, double &overlayAsk)
{
   if(InpDataSource == DATA_LOCAL)
   {
      MqlTick mt, ot;
      if(!SymbolInfoTick(g_localSymbol, mt) || !SymbolInfoTick(g_overlaySymbol, ot))
         return false;
      mainBid = mt.bid; mainAsk = mt.ask;
      overlayBid = ot.bid; overlayAsk = ot.ask;
      if(mainBid <= 0.0 || mainAsk <= 0.0 || mainAsk < mainBid) return false;
      if(overlayBid <= 0.0 || overlayAsk <= 0.0 || overlayAsk < overlayBid) return false;
      if(mt.time_msc == 0 || ot.time_msc == 0) return false;
      if(InpMaxTickAgeSec > 0)
      {
         ulong nowUtcMs = (ulong)TimeGMT() * 1000;
         long  tolMs    = (long)MathMax(0, InpClockSkewTolSec) * 1000;
         long  maxAgeMs = (long)InpMaxTickAgeSec * 1000;
         long  mainAge  = (long)nowUtcMs - (long)mt.time_msc;
         long  overAge  = (long)nowUtcMs - (long)ot.time_msc;
         if(mainAge < -tolMs || mainAge > maxAgeMs + tolMs) return false;
         if(overAge < -tolMs || overAge > maxAgeMs + tolMs) return false;
      }
      if(InpMaxTickDeltaMs > 0)
      {
         long deltaMs = (long)mt.time_msc - (long)ot.time_msc;
         if(deltaMs < 0) deltaMs = -deltaMs;
         if(deltaMs > (long)InpMaxTickDeltaMs) return false;
      }
      return true;
   }
   else
   {
      MqlTick t;
      if(!SymbolInfoTick(g_localSymbol, t)) return false;
      double lBid = t.bid, lAsk = t.ask;
      double rBid = 0.0, rAsk = 0.0;
      if(g_remoteFresh)
      {
         rBid = g_remote.bid;
         rAsk = g_remote.ask;
      }
      if(InpMySide == SIDE_MAIN)
      {
         mainBid = lBid; mainAsk = lAsk;
         overlayBid = rBid; overlayAsk = rAsk;
      }
      else
      {
         mainBid = rBid; mainAsk = rAsk;
         overlayBid = lBid; overlayAsk = lAsk;
      }
      if(mainBid <= 0.0 || mainAsk <= 0.0 || mainAsk < mainBid) return false;
      if(overlayBid <= 0.0 || overlayAsk <= 0.0 || overlayAsk < overlayBid) return false;
      return true;
   }
}

bool GetBasis(double &basis, double &mainP, double &overlayP)
{
   double mBid, mAsk, oBid, oAsk;
   if(!GetPrices(mBid, mAsk, oBid, oAsk)) return false;
   mainP = MainPriceFrom(mBid, mAsk);
   overlayP = OverlayPriceFrom(oBid, oAsk);
   if(mainP <= 0.0 || overlayP <= 0.0) return false;
   basis = overlayP - mainP;
   if(InpUsePercentage && mainP != 0.0)
      basis = (basis / mainP) * 100.0;
   return true;
}

//+------------------------------------------------------------------+
//| WRITE DATA — via pipe server                                     |
//+------------------------------------------------------------------+
void WriteMyData(const MqlTick &t, bool force = false)
{
   if(InpDataSource != DATA_PIPE) return;
   if(g_srvHandle == INVALID_HANDLE_VALUE || !g_srvConnected) return;
   static ulong lastSendUs = 0, lastChangeUs = 0, lastHeartbeatUs = 0;
   static double sBid = 0, sAsk = 0;
   ulong nowUs = GetMicrosecondCount();
   bool changed = (t.bid != sBid || t.ask != sAsk);
   if(!force)
   {
      if(changed)
      {
         if((nowUs - lastSendUs) < SEND_MIN_INTERVAL_US) return;
      }
      else
      {
         if((nowUs - lastHeartbeatUs) < SEND_HEARTBEAT_US) return;
      }
   }
   lastSendUs = nowUs;
   if(changed) lastChangeUs = nowUs;
   else        lastHeartbeatUs = nowUs;
   sBid = t.bid;
   sAsk = t.ask;
   BasisData data;
   ZeroMemory(data);
   data.sequence = ++g_writeSequence;
   data.bid = t.bid;
   data.ask = t.ask;
   data.local_tick = (long)GetTickCount64();
   data.market_tick_msc = (long)t.time_msc;
   data.login = AccountInfoInteger(ACCOUNT_LOGIN);
   data.side = (int)InpMySide;
   data.digits = g_localDigits;
   SetFixedStr(data.symbol,   g_localSymbol);
   SetFixedStr(data.broker,   g_localBroker);
   SetFixedStr(data.currency, g_localCcy);
   uchar payload[];
   if(!StructToCharArray(data, payload, 0)) return;
   int totalSize = FH_HEADER_SIZE + ArraySize(payload);
   uchar packet[];
   ArrayResize(packet, totalSize);
   ArrayInitialize(packet, 0);
   PutUInt(packet, 0, FH_PIPE_MAGIC);
   PutUShort(packet, 4, FH_PIPE_VERSION);
   PutUShort(packet, 6, FH_MSG_DATA);
   PutUInt(packet, 8, (uint)ArraySize(payload));
   PutULong(packet, 12, data.sequence);
   PutULong(packet, 20, (ulong)t.time_msc);
   for(int i = 0; i < ArraySize(payload); i++)
      packet[FH_HEADER_SIZE + i] = payload[i];
   WriteAll(packet, totalSize);
}

//+------------------------------------------------------------------+
//| READ DATA REMOTE                                                 |
//+------------------------------------------------------------------+
bool ValidatePeerIdentity(const BasisData &d);
void TrackPeerSequence(uint seq);
bool ReadRemote()
{
   HousekeepingServer();
   HousekeepingClient();
   DrainClientPipe();
   if(!g_haveRemote) return false;
   ulong nowMs = GetTickCount64();
   ulong peerTickMs = (ulong)g_remoteLatest.local_tick;
   ulong maxAgeMs   = (ulong)MathMax(1, InpMaxDataDelay) * 1000;
   ulong ageMs;
   if(nowMs >= peerTickMs) ageMs = nowMs - peerTickMs;
   else                    ageMs = 0;
   if(ageMs > maxAgeMs)
   {
      g_remoteFresh = false;
      return false;
   }
   if(InpMaxTickAgeSec > 0 && g_remoteLatest.market_tick_msc > 0)
   {
      ulong nowUtcMs  = (ulong)TimeGMT() * 1000;
      long  tickAgeMs = (long)nowUtcMs - g_remoteLatest.market_tick_msc;
      long  tolMs     = (long)MathMax(0, InpClockSkewTolSec) * 1000;
      long  maxAgeMs  = (long)InpMaxTickAgeSec * 1000;
      if(tickAgeMs < -tolMs || tickAgeMs > maxAgeMs + tolMs)
      {
         g_remoteFresh = false;
         return false;
      }
   }
   bool newPacket = (g_remoteLatest.sequence != g_lastRxSeq);
   if(newPacket)
   {
      if(!ValidatePeerIdentity(g_remoteLatest))
      {
         g_remoteFresh = false;
         return false;
      }
      g_lastRxSeq = g_remoteLatest.sequence;
      g_remote    = g_remoteLatest;
   }
   g_remoteFresh = true;
   return true;
}

bool ValidatePeerIdentity(const BasisData &d)
{
   int expectedPeerSide = (InpMySide == SIDE_MAIN) ? (int)SIDE_OVERLAY : (int)SIDE_MAIN;
   if(d.side != expectedPeerSide) return false;
   string peerSym = GetFixedStr(d.symbol);
   if(StringLen(g_peerExpectedSymbol) > 0 && peerSym != g_peerExpectedSymbol) return false;
   if(d.bid <= 0.0 || d.ask <= 0.0 || d.ask < d.bid) return false;
   if(d.digits < 1 || d.digits > 8) return false;
   return true;
}

void TrackPeerSequence(uint seq)
{
   if(!g_peerSeqInit)
   {
      g_peerSeqInit  = true;
      g_peerLastSeq  = seq;
      g_peerGapCount = 0;
      return;
   }
   if(seq < g_peerLastSeq && (g_peerLastSeq - seq) > 1000)
   {
      g_peerLastSeq = seq;
      g_peerGapEvents = 0;
      g_peerGapCount = 0;
      return;
   }
   if(seq <= g_peerLastSeq) return;
   if(seq > g_peerLastSeq + 1)
   {
      uint lost = seq - g_peerLastSeq - 1;
      g_peerGapEvents++;
      g_peerGapCount += lost;
      g_gapWinEvents++;
      g_gapWinLost   += lost;
      ulong nowMs = GetTickCount64();
      if(g_lastGapLogMs == 0) g_lastGapLogMs = nowMs;
      if(nowMs - g_lastGapLogMs >= GAP_LOG_INTERVAL_MS)
      {
         PrintFormat("ℹ️ PEER gap ringkas: +%u lost (%u event)", g_gapWinLost, g_gapWinEvents);
         g_gapWinEvents = 0;
         g_gapWinLost   = 0;
         g_lastGapLogMs = nowMs;
      }
   }
   g_peerLastSeq = seq;
}

//+------------------------------------------------------------------+
//| OBJEK: label + segmen garis                                      |
//+------------------------------------------------------------------+
int SelfWindow() { return ChartWindowFind(); }
void SetLabel(long chart, int win, string name, int x, int y, string txt, color clr,
              bool bold, int fs)
{
   if(ObjectFind(chart, name) < 0)
   {
      ObjectCreate(chart, name, OBJ_LABEL, win, 0, 0);
      ObjectSetInteger(chart, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(chart, name, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
      ObjectSetInteger(chart, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(chart, name, OBJPROP_FONTSIZE, fs);
      ObjectSetInteger(chart, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chart, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chart, name, OBJPROP_ZORDER, 60);
   }
   ObjectSetInteger(chart, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(chart, name, OBJPROP_FONT, (bold) ? "Arial Bold" : "Consolas");
   ObjectSetString(chart, name, OBJPROP_TEXT, txt);
   ObjectSetInteger(chart, name, OBJPROP_COLOR, clr);
}
void TrendSeg(long chart, int win, string name, datetime t1, double p1,
              datetime t2, double p2, color clr, int width, ENUM_LINE_STYLE style)
{
   if(ObjectFind(chart, name) < 0)
   {
      ObjectCreate(chart, name, OBJ_TREND, win, t1, p1, t2, p2);
      ObjectSetInteger(chart, name, OBJPROP_RAY_LEFT, false);
      ObjectSetInteger(chart, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(chart, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(chart, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(chart, name, OBJPROP_BACK, false);
      ObjectSetInteger(chart, name, OBJPROP_ZORDER, 10);
   }
   ObjectMove(chart, name, 0, t1, p1);
   ObjectMove(chart, name, 1, t2, p2);
   ObjectSetInteger(chart, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(chart, name, OBJPROP_WIDTH, width);
   ObjectSetInteger(chart, name, OBJPROP_STYLE, style);
}

//+------------------------------------------------------------------+
//| MA & BAND untuk RING SAMPEL                                      |
//+------------------------------------------------------------------+
double QuantileOf(double &src[], int count, double pct);
bool ComputeRingMA(ulong seq, double &ma, double &up, double &dn)
{
   int M = g_mPeriod;
   if(seq < (ulong)(M - 1)) return false;
   ulong start = seq - (ulong)(M - 1);
   double sum = 0.0;
   int    cnt = 0;
   for(ulong k = start; k <= seq; k++)
   {
      int s = (int)(k % (ulong)g_cap);
      if(g_bValid[s] || k == seq)
      {
         sum += g_bRing[s];
         cnt++;
      }
   }
   int minReq = MathMax(1, g_effMinValidSamples);
   if(cnt < minReq) return false;
   ma = sum / cnt;
   double sum_up_dev = 0.0, sum_down_dev = 0.0;
   int    count_up = 0, count_down = 0;
   for(ulong k = start; k <= seq; k++)
   {
      int s = (int)(k % (ulong)g_cap);
      if(g_bValid[s] || k == seq)
      {
         double dev = g_bRing[s] - ma;
         if(dev > 0)      { sum_up_dev   += dev * dev; count_up++;   }
         else if(dev < 0) { sum_down_dev += dev * dev; count_down++; }
      }
   }
   if(count_up < 2 && count_down < 2) return false;
   double stdDevTotal = (cnt > 1) ? MathSqrt((sum_up_dev + sum_down_dev) / cnt) : 0.0;
   double stdDevUp, stdDevDown;
   if(count_up >= 2)      stdDevUp = MathSqrt(sum_up_dev / count_up);
   else if(count_up == 0) stdDevUp = 0.0;
   else                   stdDevUp = stdDevTotal;
   if(count_down >= 2)      stdDevDown = MathSqrt(sum_down_dev / count_down);
   else if(count_down == 0) stdDevDown = 0.0;
   else                     stdDevDown = stdDevTotal;
   double K = InpBandMultiplier;

   if(InpBandMethod == BAND_ADAPTIVE && InpAdaptiveBeta > 0.0)
   {
      int fP = MathMax(2, g_effVolFastPeriod);
      int sP = MathMax(fP + 1, g_effVolSlowPeriod);
      ulong fStart = (seq >= (ulong)fP) ? seq - (ulong)fP : 0;
      ulong sStart = (seq >= (ulong)sP) ? seq - (ulong)sP : 0;
      double fSum = 0.0, sSum = 0.0;
      int    fN = 0,    sN = 0;
      double fDeltas[], sDeltas[];
      ArrayResize(fDeltas, MathMax(0, (int)(seq - fStart)));
      ArrayResize(sDeltas, MathMax(0, (int)(seq - sStart)));
      for(ulong j = fStart + 1; j <= seq; j++)
      {
         int sj  = (int)(j % (ulong)g_cap);
         int sjp = (int)((j - 1) % (ulong)g_cap);
         if(g_bValid[sj] && g_bValid[sjp])
         {
            fDeltas[fN] = g_bRing[sj] - g_bRing[sjp];
            fSum += fDeltas[fN];
            fN++;
         }
      }
      for(ulong j = sStart + 1; j <= seq; j++)
      {
         int sj  = (int)(j % (ulong)g_cap);
         int sjp = (int)((j - 1) % (ulong)g_cap);
         if(g_bValid[sj] && g_bValid[sjp])
         {
            sDeltas[sN] = g_bRing[sj] - g_bRing[sjp];
            sSum += sDeltas[sN];
            sN++;
         }
      }
      if(fN >= 2 && sN >= 2)
      {
         double fMean = fSum / fN, sMean = sSum / sN;
         double fVar = 0.0, sVar = 0.0;
         for(int k = 0; k < fN; k++) fVar += MathPow(fDeltas[k] - fMean, 2);
         for(int k = 0; k < sN; k++) sVar += MathPow(sDeltas[k] - sMean, 2);
         fVar /= fN; sVar /= sN;
         double sigFast = MathSqrt(fVar), sigSlow = MathSqrt(sVar);
         if(sigSlow > 0.0)
         {
            double R = sigFast / sigSlow;
            double beta = InpAdaptiveBeta;
            double Kraw = InpBandMultiplier * MathPow(R, beta);
            if(InpAdaptiveDir == ADAPTIVE_TIGHTEN)
               Kraw = InpBandMultiplier * MathPow(R, -beta);
            K = MathMax(InpAdaptiveKMin, MathMin(InpAdaptiveKMax, Kraw));
            g_lastAdaptK = K;
         }
      }
   }

   if(InpBandMethod == BAND_QUANTILE)
   {
      int qWin = MathMax(2, g_effQuantileWindow);
      if(g_effUpperQuantile <= g_effLowerQuantile) return false;
      ulong qFromULong = (seq >= (ulong)qWin) ? seq - (ulong)qWin : 0;
      long qToLong = (long)seq - 1;
      if(qToLong < (long)qFromULong) return false;
      double resid[];
      int qCount = (int)(qToLong - (long)qFromULong + 1);
      if(qCount < 2) return false;
      ArrayResize(resid, qCount);
      int validN = 0;
      for(ulong j = qFromULong; (long)j <= qToLong; j++)
      {
         int s = (int)(j % (ulong)g_cap);
         if(g_bValid[s] && g_maValid[s])
         {
            resid[validN] = g_bRing[s] - g_maRing[s];
            validN++;
         }
      }
      if(validN < MIN_QUANTILE_SAMPLES) return false;
      ArrayResize(resid, validN);
      double upQ = QuantileOf(resid, validN, g_effUpperQuantile);
      double dnQ = QuantileOf(resid, validN, g_effLowerQuantile);
      up = ma + upQ;
      dn = ma + dnQ;
      g_lastEdgeUp = upQ;
      g_lastEdgeDn = dnQ;
      return true;
   }

   g_lastEdgeUp = K * stdDevUp;
   g_lastEdgeDn = -K * stdDevDown;
   up = ma + K * stdDevUp;
   dn = ma - K * stdDevDown;
   return true;
}

//+------------------------------------------------------------------+
//| STYLE BAND PER METODE — identitas visual di chart                |
//| ASYMMETRIC=SOLID, ADAPTIVE=DASH, QUANTILE=DOT                    |
//+------------------------------------------------------------------+
ENUM_LINE_STYLE BandLineStyle()
{
   if(InpBandMethod == BAND_ASYMMETRIC) return STYLE_SOLID;
   if(InpBandMethod == BAND_ADAPTIVE)   return STYLE_DASH;
   return STYLE_DOT;   // BAND_QUANTILE
}

//+------------------------------------------------------------------+
//| PUSH SAMPEL + GAMBAR SEGMEN OBJEK                                |
//+------------------------------------------------------------------+
void PushSample(datetime t, double basis)
{
   ulong seq  = g_sampleSeq;
   int   slot = (int)(seq % (ulong)g_cap);
   datetime tUse = t;
   g_bRing[slot]  = basis;
   g_tRing[slot]  = tUse;
   g_bValid[slot] = true;
   int win = SelfWindow();
   if(seq > 0 && win >= 0)
   {
      int pslot = (int)((seq - 1) % (ulong)g_cap);
      if(g_bValid[pslot])
      {
         color bc = (basis >= 0.0) ? InpColorContango : InpColorBackwardation;
         TrendSeg(0, win, g_prefix + "b_" + IntegerToString(slot),
                  g_tRing[pslot], g_bRing[pslot], tUse, basis, bc,
                  InpLineWidth, STYLE_SOLID);
      }
   }
   double ma, up, dn;
   bool has = ComputeRingMA(seq, ma, up, dn);
   g_maValid[slot] = has;
   if(has)
   {
      g_maRing[slot] = ma;
      g_upRing[slot] = up;
      g_dnRing[slot] = dn;
      if(seq > 0 && win >= 0)
      {
         int pslot = (int)((seq - 1) % (ulong)g_cap);
         if(g_maValid[pslot] && g_bValid[pslot])
         {
            datetime tp = g_tRing[pslot];
            TrendSeg(0, win, g_prefix + "ma_" + IntegerToString(slot),
                     tp, g_maRing[pslot], tUse, ma, InpMAColor, 1, STYLE_SOLID);
            TrendSeg(0, win, g_prefix + "up_" + IntegerToString(slot),
                     tp, g_upRing[pslot], tUse, up, InpResistanceColor, 1, BandLineStyle());
            TrendSeg(0, win, g_prefix + "dn_" + IntegerToString(slot),
                     tp, g_dnRing[pslot], tUse, dn, InpSupportColor, 1, BandLineStyle());
         }
      }
   }
   g_sampleSeq = seq + 1;
}

//+------------------------------------------------------------------+
//| SKALA Y                                                          |
//+------------------------------------------------------------------+
void ExtendRange(double v, double &mn, double &mx)
{
   if(v < mn) mn = v;
   if(v > mx) mx = v;
}
void UpdateScale()
{
   if(InpRenderMode == RENDER_PLOT) return;
   double mn = DBL_MAX, mx = -DBL_MAX;
   ulong n = g_sampleSeq;
   if(n > (ulong)g_cap) n = (ulong)g_cap;
   for(ulong k = g_sampleSeq - n; k < g_sampleSeq; k++)
   {
      int s = (int)(k % (ulong)g_cap);
      if(g_bValid[s]) ExtendRange(g_bRing[s], mn, mx);
      if(g_maValid[s])
      {
         ExtendRange(g_maRing[s], mn, mx);
         ExtendRange(g_upRing[s], mn, mx);
         ExtendRange(g_dnRing[s], mn, mx);
      }
   }
   if(InpRenderMode == RENDER_BOTH && g_firstLiveIndex >= 0)
   {
      int rt = ArraySize(BasisBuffer);
      if(rt > 0)
      {
         int perSec = (int)PeriodSeconds();
         if(perSec <= 0) perSec = 60;
         int K = (int)MathMin((double)rt,
                              (double)(g_cap * MathMax(1, InpChartSampleSec)) / perSec + 10.0);
         for(int i = rt - K; i < rt; i++)
         {
            if(i < g_firstLiveIndex) continue;
            if(BasisBuffer[i]     != EMPTY_VALUE) ExtendRange(BasisBuffer[i],     mn, mx);
            if(MABuffer[i]        != EMPTY_VALUE) ExtendRange(MABuffer[i],        mn, mx);
            if(UpperBandBuffer[i] != EMPTY_VALUE) ExtendRange(UpperBandBuffer[i], mn, mx);
            if(LowerBandBuffer[i] != EMPTY_VALUE) ExtendRange(LowerBandBuffer[i], mn, mx);
         }
      }
   }
   if(mn > mx) return;
   double pad = (mx - mn) * 0.15;
   if(pad <= 0.0) pad = MathMax(MathAbs(mx) * 0.05, 1e-6);
   IndicatorSetDouble(INDICATOR_MINIMUM, mn - pad);
   IndicatorSetDouble(INDICATOR_MAXIMUM, mx + pad);
}

//+------------------------------------------------------------------+
//| LABEL NILAI TERAKHIR                                             |
//+------------------------------------------------------------------+
void UpdateCurVal(double basis)
{
   int win = SelfWindow();
   if(win < 0) return;
   datetime t = 0;
   if(InpRenderMode == RENDER_PLOT) t = iTime(_Symbol, PERIOD_CURRENT, 0);
   else
   {
      if(g_sampleSeq < 1) return;
      int s = (int)((g_sampleSeq - 1) % (ulong)g_cap);
      t = g_tRing[s];
   }
   if(t <= 0) return;
   string nm = g_prefix + "curval";
   if(ObjectFind(0, nm) < 0)
   {
      ObjectCreate(0, nm, OBJ_TEXT, win, t, basis);
      ObjectSetInteger(0, nm, OBJPROP_ANCHOR, ANCHOR_LEFT);
      ObjectSetInteger(0, nm, OBJPROP_FONTSIZE, 9);
      ObjectSetString(0, nm, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, nm, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, nm, OBJPROP_ZORDER, 20);
   }
   ObjectMove(0, nm, 0, t, basis);
   ObjectSetString(0, nm, OBJPROP_TEXT, DoubleToString(basis, g_dispDigits));
   ObjectSetInteger(0, nm, OBJPROP_COLOR,
                    (basis >= 0) ? InpColorContango : InpColorBackwardation);
}

//+------------------------------------------------------------------+
//| PRICE EXTRACTOR                                                  |
//+------------------------------------------------------------------+
double HistMainPrice(const MqlRates &r) { return r.close; }
double HistOverlayPrice(const MqlRates &r) { return r.close; }

//+------------------------------------------------------------------+
//| FILL LOCAL HISTORY                                               |
//+------------------------------------------------------------------+
bool FillLocalHistory(const int rates_total, const datetime &time[])
{
   if(InpDataSource != DATA_LOCAL) return false;
   if(!InpFillLocalHistory) return false;
   if(rates_total < 2) return false;

   datetime timeLs[];
   ArrayResize(timeLs, rates_total);
   bool isSeries = ArrayGetAsSeries(time);
   for(int i = 0; i < rates_total; i++)
      timeLs[i] = isSeries ? time[rates_total - 1 - i] : time[i];

   int histBars = (InpHistoryBars > 0) ? InpHistoryBars : rates_total;
   int n = MathMin(rates_total, histBars);
   if(n < 2) return false;
   if(!SymbolSelect(g_localSymbol,   true)) return false;
   if(!SymbolSelect(g_overlaySymbol, true)) return false;

   MqlRates mainRt[], overRt[];
   ArraySetAsSeries(mainRt, false);
   ArraySetAsSeries(overRt, false);
   int copiedM = CopyRates(g_localSymbol,   PERIOD_CURRENT, 0, n, mainRt);
   int copiedO = CopyRates(g_overlaySymbol, PERIOD_CURRENT, 0, n, overRt);
   if(copiedM <= 0 || copiedO <= 0) return false;

   int countM = copiedM, countO = copiedO;
   for(int i = 0; i < rates_total; i++)
   {
      BasisBuffer[i]     = EMPTY_VALUE;
      MABuffer[i]        = EMPTY_VALUE;
      UpperBandBuffer[i] = EMPTY_VALUE;
      LowerBandBuffer[i] = EMPTY_VALUE;
      ColorBuffer[i]     = 0.0;
   }

   int iM = countM - 1;
   int iO = countO - 1;
   int filled = 0;
   int skippedTimeMismatch = 0;
   for(int i = rates_total - 1; i >= 0; i--)
   {
      if(iM < 0 || iO < 0) break;
      datetime ct = timeLs[i];
      while(iM >= 0 && mainRt[iM].time > ct) iM--;
      while(iO >= 0 && overRt[iO].time > ct) iO--;
      if(iM < 0 || iO < 0) break;
      datetime tM = mainRt[iM].time;
      datetime tO = overRt[iO].time;
      if(tM == ct && tO == ct)
      {
         double m = HistMainPrice(mainRt[iM]);
         double o = HistOverlayPrice(overRt[iO]);
         if(MathIsValidNumber(m) && MathIsValidNumber(o) && m > 0.0 && o > 0.0)
         {
            double basis = o - m;
            if(InpUsePercentage && m != 0.0) basis = (basis / m) * 100.0;
            BasisBuffer[i] = basis;
            ColorBuffer[i] = (basis >= 0.0) ? 0.0 : 1.0;
            filled++;
         }
      }
      else skippedTimeMismatch++;
   }

   g_firstLiveIndex = 0;
   int rt = ArraySize(BasisBuffer);
   for(int i = 0; i < rt; i++)
   {
      if(BasisBuffer[i] == EMPTY_VALUE)
      {
         MABuffer[i]        = EMPTY_VALUE;
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         continue;
      }
      ComputeBarMA(i);
   }

   if(InpDataSource == DATA_LOCAL && InpEnableSignals && g_barsElapsed < InpPipeWarmupBars)
   {
      g_barsElapsed = InpPipeWarmupBars + 1;
      g_signalReady = true;
   }

   int lastIdx = ArraySize(BasisBuffer) - 1;
   while(lastIdx >= 0 && BasisBuffer[lastIdx] == EMPTY_VALUE) lastIdx--;
   if(lastIdx >= 0)
   {
      datetime targetTime = timeLs[lastIdx];
      for(int k = ArraySize(mainRt) - 1; k >= 0; k--)
      {
         if(mainRt[k].time == targetTime)
         {
            g_lastBasis = BasisBuffer[lastIdx];
            g_lastMainP = HistMainPrice(mainRt[k]);
            for(int j = ArraySize(overRt) - 1; j >= 0; j--)
            {
               if(overRt[j].time == targetTime)
               {
                  g_lastOverlayP = HistOverlayPrice(overRt[j]);
                  break;
               }
            }
            g_lastBasisValid = true;
            break;
         }
      }
   }

   int statNeed = MathMax(MathMax(g_mPeriod, g_effQuantileWindow), g_effVolSlowPeriod) + 20;
   int maFloor  = g_mPeriod + 5;
   g_histNeed   = statNeed;
   g_histFilled = filled;
   if(filled >= statNeed)
   {
      g_histStatus = HIST_READY;
      //--- carry-over fix: bar tertutup SEBELUM attach (hasil history fill)
      //    tidak boleh dievaluasi sebagai sinyal baru. Konsumsi bar closed
      //    saat ini supaya sinyal hanya lahir dari bar yang tertutup SETELAH
      //    indikator berjalan (ARMED tidak bisa dibentuk dari state history).
      if(g_lastClosedBarTime == 0)
      {
         datetime cbT = iTime(_Symbol, PERIOD_CURRENT, 1);
         if(cbT > 0) g_lastClosedBarTime = cbT;
      }
   }
   else if(filled >= maFloor)  g_histStatus = HIST_PARTIAL;
   else
   {
      for(int i = 0; i < rates_total; i++)
      {
         BasisBuffer[i]     = EMPTY_VALUE;
         MABuffer[i]        = EMPTY_VALUE;
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         ColorBuffer[i]     = 0.0;
      }
      g_histStatus = HIST_LOADING;
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| QUANTILE HELPER                                                  |
//+------------------------------------------------------------------+
double QuantileOf(double &src[], int count, double pct)
{
   if(count <= 0) return 0.0;
   if(count == 1) return src[0];
   double tmp[];
   if(ArrayResize(tmp, count) < 0) return 0.0;
   for(int k = 0; k < count; k++) tmp[k] = src[k];
   ArraySort(tmp);
   double pos = pct * (count - 1);
   int lo = (int)MathFloor(pos);
   int hi = (int)MathCeil(pos);
   if(lo < 0) lo = 0;
   if(hi >= count) hi = count - 1;
   if(lo == hi) return tmp[lo];
   double frac = pos - lo;
   return tmp[lo] + frac * (tmp[hi] - tmp[lo]);
}

//+------------------------------------------------------------------+
//| PLOT PER-BAR: MA & band                                          |
//+------------------------------------------------------------------+
bool ComputeBarMA(int i)
{
   int M = g_mPeriod;
   int from = i - M + 1;
   if(from < g_firstLiveIndex) from = g_firstLiveIndex;
   if(from < 0) from = 0;
   double sum = 0.0;
   int    cnt = 0;
   for(int j = from; j <= i; j++)
   {
      if(BasisBuffer[j] != EMPTY_VALUE)
      {
         sum += BasisBuffer[j];
         cnt++;
      }
   }
   int minReq = MathMax(1, g_effMinValidSamples);
   if(cnt < minReq) return false;
   double mean = sum / cnt;
   MABuffer[i] = mean;

   if(InpBandMethod == BAND_QUANTILE)
   {
      int qWin = MathMax(2, g_effQuantileWindow);
      int qFrom = i - qWin;
      if(qFrom < g_firstLiveIndex) qFrom = g_firstLiveIndex;
      if(qFrom < 0) qFrom = 0;
      int qTo = i - 1;
      if(qTo < qFrom)
      {
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         return false;
      }
      int qCount = qTo - qFrom + 1;
      if(qCount < 2)
      {
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         return false;
      }
      double resid[];
      ArrayResize(resid, qCount);
      int validN = 0;
      for(int j = qFrom; j <= qTo; j++)
      {
         if(BasisBuffer[j] != EMPTY_VALUE && MABuffer[j] != EMPTY_VALUE)
         {
            resid[validN] = BasisBuffer[j] - MABuffer[j];
            validN++;
         }
      }
      if(validN < MIN_QUANTILE_SAMPLES)
      {
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         return false;
      }
      ArrayResize(resid, validN);
      if(g_effUpperQuantile <= g_effLowerQuantile)
      {
         UpperBandBuffer[i] = EMPTY_VALUE;
         LowerBandBuffer[i] = EMPTY_VALUE;
         return false;
      }
      double upQ = QuantileOf(resid, validN, g_effUpperQuantile);
      double dnQ = QuantileOf(resid, validN, g_effLowerQuantile);
      UpperBandBuffer[i] = mean + upQ;
      LowerBandBuffer[i] = mean + dnQ;
      g_lastEdgeUp = upQ;
      g_lastEdgeDn = dnQ;
      return true;
   }

   double sum_up_dev = 0.0, sum_down_dev = 0.0;
   int    count_up = 0,    count_down = 0;
   for(int j = from; j <= i; j++)
   {
      if(BasisBuffer[j] != EMPTY_VALUE)
      {
         double dev = BasisBuffer[j] - mean;
         if(dev > 0)      { sum_up_dev   += dev * dev; count_up++;   }
         else if(dev < 0) { sum_down_dev += dev * dev; count_down++; }
      }
   }
   if(count_up < 2 && count_down < 2)
   {
      UpperBandBuffer[i] = EMPTY_VALUE;
      LowerBandBuffer[i] = EMPTY_VALUE;
      return false;
   }
   double sumTotalDev = sum_up_dev + sum_down_dev;
   double stdDevTotal = (cnt > 1) ? MathSqrt(sumTotalDev / cnt) : 0.0;
   double stdDevUp, stdDevDown;
   if(count_up >= 2)      stdDevUp = MathSqrt(sum_up_dev / count_up);
   else if(count_up == 0) stdDevUp = 0.0;
   else                   stdDevUp = stdDevTotal;
   if(count_down >= 2)      stdDevDown = MathSqrt(sum_down_dev / count_down);
   else if(count_down == 0) stdDevDown = 0.0;
   else                     stdDevDown = stdDevTotal;

   double K = InpBandMultiplier;
   if(InpBandMethod == BAND_ADAPTIVE && InpAdaptiveBeta > 0.0)
   {
      int fP = MathMax(2, g_effVolFastPeriod);
      int sP = MathMax(fP + 1, g_effVolSlowPeriod);
      int fFrom = i - fP;
      int sFrom = i - sP;
      if(fFrom < g_firstLiveIndex) fFrom = g_firstLiveIndex;
      if(sFrom < g_firstLiveIndex) sFrom = g_firstLiveIndex;
      if(fFrom < 0) fFrom = 0;
      if(sFrom < 0) sFrom = 0;
      double fSum = 0.0, sSum = 0.0;
      int    fCnt = 0,    sCnt = 0;
      double fDeltas[], sDeltas[];
      ArrayResize(fDeltas, MathMax(0, i - fFrom));
      ArrayResize(sDeltas, MathMax(0, i - sFrom));
      int fN = 0, sN = 0;
      for(int j = fFrom + 1; j <= i; j++)
      {
         if(BasisBuffer[j] != EMPTY_VALUE && BasisBuffer[j-1] != EMPTY_VALUE)
         {
            fDeltas[fN] = BasisBuffer[j] - BasisBuffer[j-1];
            fSum += fDeltas[fN];
            fN++;
         }
      }
      for(int j = sFrom + 1; j <= i; j++)
      {
         if(BasisBuffer[j] != EMPTY_VALUE && BasisBuffer[j-1] != EMPTY_VALUE)
         {
            sDeltas[sN] = BasisBuffer[j] - BasisBuffer[j-1];
            sSum += sDeltas[sN];
            sN++;
         }
      }
      if(fN >= 2 && sN >= 2)
      {
         double fMean = fSum / fN, sMean = sSum / sN;
         double fVar = 0.0, sVar = 0.0;
         for(int k = 0; k < fN; k++) fVar += MathPow(fDeltas[k] - fMean, 2);
         for(int k = 0; k < sN; k++) sVar += MathPow(sDeltas[k] - sMean, 2);
         fVar /= fN; sVar /= sN;
         double sigFast = MathSqrt(fVar), sigSlow = MathSqrt(sVar);
         if(sigSlow > 0.0)
         {
            double R = sigFast / sigSlow;
            double beta = InpAdaptiveBeta;
            double Kraw = InpBandMultiplier * MathPow(R, beta);
            if(InpAdaptiveDir == ADAPTIVE_TIGHTEN)
               Kraw = InpBandMultiplier * MathPow(R, -beta);
            K = MathMax(InpAdaptiveKMin, MathMin(InpAdaptiveKMax, Kraw));
            g_lastAdaptK = K;
         }
      }
   }
   g_lastEdgeUp = K * stdDevUp;
   g_lastEdgeDn = -K * stdDevDown;
   UpperBandBuffer[i] = mean + K * stdDevUp;
   LowerBandBuffer[i] = mean - K * stdDevDown;
   return true;
}

void UpdateFormingBar()
{
   if(InpRenderMode == RENDER_OBJECT) return;
   if(g_firstLiveIndex < 0) return;
   int rt = ArraySize(BasisBuffer);
   if(rt <= 0) return;
   int last = rt - 1;
   if(last < g_firstLiveIndex) return;
   if(g_lastBasisValid)
   {
      BasisBuffer[last] = g_lastBasis;
      ColorBuffer[last] = (g_lastBasis >= 0.0) ? 0.0 : 1.0;
      if(!ComputeBarMA(last))
      {
         MABuffer[last]        = EMPTY_VALUE;
         UpperBandBuffer[last] = EMPTY_VALUE;
         LowerBandBuffer[last] = EMPTY_VALUE;
      }
   }
}

//+------------------------------------------------------------------+
//| PANEL INFO                                                       |
//+------------------------------------------------------------------+
void DrawPanelOn(long chart, int win, string locTag = "")
{
   int  x  = MathMax(0, InpPanelX);
   int  y0 = MathMax(0, InpPanelY);
   int  dy = 18;
   int  fs = (InpFontSize < 8) ? 10 : InpFontSize;
   string tag  = (StringLen(locTag) > 0) ? (locTag + "_") : "";
   string base = g_prefix + "p_" + tag;
#define PL(idx, yoff, txt, clr, bold) \
   SetLabel(chart, win, base+"l"+IntegerToString(idx), x, y0+(yoff), txt, clr, bold, fs)
#define PL_DEL(idx) ObjectDelete(chart, base+"l"+IntegerToString(idx))

   string mode_tag = (InpDataSource == DATA_LOCAL)
                     ? "LOCAL"
                     : ("PIPE/" + (string)((InpMySide == SIDE_MAIN) ? "MAIN" : "OVERLAY"));
   if(!g_lastBasisValid)
   {
      PL(0, 0,    "HYBRID BASIS MONITOR [" + mode_tag + "]", clrWhite, true);
      PL(1, dy,   "Menunggu data...", clrYellow, false);
      for(int i = 2; i <= 9; i++) PL_DEL(i);
      ChartRedraw(chart);
      return;
   }

   string mainSym, overlaySym;
   int    mainDg, overlayDg;
   if(InpDataSource == DATA_LOCAL)
   {
      mainSym = g_localSymbol;    mainDg = g_localDigits;
      overlaySym = g_overlaySymbol; overlayDg = g_overlayDigits;
   }
   else
   {
      if(InpMySide == SIDE_MAIN)
      {
         mainSym = g_localSymbol;
         mainDg  = g_localDigits;
         overlaySym = g_haveRemote ? GetFixedStr(g_remote.symbol) : "?";
         overlayDg  = g_haveRemote ? g_remote.digits : g_localDigits;
      }
      else
      {
         mainSym = g_haveRemote ? GetFixedStr(g_remote.symbol) : "?";
         mainDg  = g_haveRemote ? g_remote.digits : g_localDigits;
         overlaySym = g_localSymbol;
         overlayDg  = g_localDigits;
      }
   }

   int    dgt          = MathMax(mainDg, overlayDg);
   double basis        = g_lastBasis;
   bool   is_contango  = (basis >= 0.0);
   color  status_clr   = is_contango ? InpColorContango : InpColorBackwardation;
   string status       = is_contango ? "CONTANGO (Premium)" : "BACKWARDATION (Discount)";
   string basis_txt = "Basis   : " + DoubleToString(basis, dgt);
   if(InpUsePercentage) basis_txt += " %";

   PL(0, 0,    "HYBRID BASIS MONITOR [" + mode_tag + "]", clrWhite, true);
   PL(1, dy,   "Main    : " + mainSym    + " @ " + DoubleToString(g_lastMainP,    mainDg),    clrYellow, false);
   PL(2, dy*2, "Overlay : " + overlaySym + " @ " + DoubleToString(g_lastOverlayP, overlayDg), clrYellow, false);
   PL(3, dy*3, basis_txt, clrYellow, false);
   PL(4, dy*4, status, status_clr, true);

   if(InpShowSignalPanel && InpEnableSignals && !g_signalReady)
   {
      PL(5, dy*5, StringFormat("Warmup   : %d/%d bars", g_barsElapsed, InpPipeWarmupBars), clrSilver, false);
      for(int i = 6; i <= 8; i++) PL_DEL(i);
   }
   else if(InpShowSignalPanel && InpEnableSignals)
   {
      if(g_lastSignalText != "")
         PL(5, dy*5, "Last Signal : " + g_lastSignalText, g_lastSignalColor, true);
      else if(g_armedText != "")
         PL(5, dy*5, "Status       : " + g_armedText, g_armedColor, true);
      else
         PL_DEL(5);

      string pos_txt;
      color  pos_clr;
      if(g_inSellPos)      { pos_txt = "Pos : SELL (SHORT basis)"; pos_clr = InpColorBackwardation; }
      else if(g_inBuyPos)  { pos_txt = "Pos : BUY  (LONG basis) "; pos_clr = InpColorContango;      }
      else                 { pos_txt = "Pos : Flat";                pos_clr = clrSilver;            }
      PL(6, dy*6, pos_txt, pos_clr, false);

      if(g_lastSignalText != "" && g_armedText != "")
         PL(7, dy*7, "Status       : " + g_armedText, g_armedColor, true);
      else
         PL_DEL(7);

      string bandTxt;
      if(InpBandMethod == BAND_ASYMMETRIC)
         bandTxt = StringFormat("Band : ASYM K=%.1f", InpBandMultiplier);
      else if(InpBandMethod == BAND_ADAPTIVE)
      {
         bandTxt = StringFormat("Band : ADAPT %s b=%.2f",
                                 (InpAdaptiveDir == ADAPTIVE_WIDEN) ? "WIDEN" : "TIGHTEN",
                                 InpAdaptiveBeta);
         if(g_lastAdaptK > 0.0) bandTxt += StringFormat(" K=%.2f", g_lastAdaptK);
      }
      else
      {
         bandTxt = StringFormat("Band : QUANT Q%02d/Q%02d w=%d",
                                 (int)MathRound(g_effUpperQuantile * 100.0),
                                 (int)MathRound(g_effLowerQuantile * 100.0),
                                 g_effQuantileWindow);
         if(g_lastEdgeUp != EMPTY_VALUE)
            bandTxt += StringFormat(" up=%+.2f dn=%+.2f", g_lastEdgeUp, g_lastEdgeDn);
      }
      PL(8, dy*8, bandTxt, clrSilver, false);
   }
   else
   {
      for(int i = 5; i <= 8; i++) PL_DEL(i);
   }

   string histTxt = "";
   color  histClr = clrSilver;
   if(InpDataSource == DATA_LOCAL)
   {
      if(g_histStatus == HIST_READY)        { histTxt = StringFormat("Hist  : READY %d/%d bars", g_histFilled, g_histNeed); histClr = clrLime; }
      else if(g_histStatus == HIST_PARTIAL) { histTxt = StringFormat("Hist  : PARTIAL %d/%d", g_histFilled, g_histNeed); histClr = clrYellow; }
      else if(g_histStatus == HIST_LOADING) { histTxt = StringFormat("Hist  : LOADING (%d/%d)", g_fillAttempts, 30); histClr = clrSilver; }
      else                                  { histTxt = "Hist  : LIVE ONLY"; histClr = clrOrange; }
   }
   else
   {
      string tx   = g_remoteFresh ? "TX fresh" : "TX stale";
      string mk   = (InpMaxTickAgeSec > 0) ? (g_remoteFresh ? " | Mkt fresh" : " | Mkt stale") : "";
      histTxt = "Hist  : LIVE ONLY | " + tx + mk;
      histClr = g_remoteFresh ? clrLime : clrRed;
   }
   PL(9, dy*9, histTxt, histClr, false);
   ChartRedraw(chart);
#undef PL_DEL
#undef PL
}

//+------------------------------------------------------------------+
//| SHADOW PANEL (v2.10) — baca GlobalVariable EA v1.27+             |
//|   Menampilkan status Shadow Execution: Mirror, vP/L, W/L, dll.   |
//|   Bila GV tidak tersedia (EA v1.27 belum running atau magic     |
//|   salah), tampilkan placeholder ramah tanpa crash.                |
//+------------------------------------------------------------------+
void UpdateShadowPanel(long chart, int win, string locTag = "")
{
   int  x  = MathMax(0, InpPanelX);
   //--- Offset di bawah panel utama (10 slot main + 1 gap = 11 baris)
   int  y0 = MathMax(0, InpPanelY) + 11 * 18;
   int  dy = 18;
   int  fs = (InpFontSize < 8) ? 10 : InpFontSize;
   string tag  = (StringLen(locTag) > 0) ? (locTag + "_") : "";
   string base = g_prefix + "sh_" + tag;
#define SH(idx, yoff, txt, clr, bold) \
   SetLabel(chart, win, base+"l"+IntegerToString(idx), x, y0+(yoff), txt, clr, bold, fs)
#define SH_DEL(idx) ObjectDelete(chart, base+"l"+IntegerToString(idx))

   //--- Header selalu ditampilkan (magic efektif: input manual atau auto-discover)
   long effMagic = InpShadowMagic;
   if(effMagic == 0)
   {
      //--- v2.12: auto-discover magic dari marker GV chart-id (publish EA v1.33).
      //    EA setiap chart tulis HB_Shadow_EA_ChartID_<chartId> = <magic>.
      //    IND baca via ChartID() sendiri → exact match, nol ambiguitas multi-EA.
      //    Sebelumnya: InpShadowMagic default 0 → placeholder "Set InpShadowMagic"
      //    tampil terus walau EA aktif → panel timpa dgn instance lain.
      string gvMarker = StringFormat("HB_Shadow_EA_ChartID_%I64d", (long)ChartID());
      if(GlobalVariableCheck(gvMarker))
         effMagic = (long)GlobalVariableGet(gvMarker);  // 1-arg form: return double value langsung
   }
   SH(0, 0, StringFormat("🎭 SHADOW MONITOR [magic=%I64d%s]", effMagic,
                         (InpShadowMagic == 0 && effMagic != 0) ? " (auto)" : ""), clrWhite, true);

   //--- Bila magic masih belum diketahui (manual 0 + auto-discover gagal),
   //    tampilkan instruksi + bersihkan slot lain
   if(effMagic == 0)
   {
      SH(1, dy,   "Set InpShadowMagic = magic EA v1.29", clrSilver, false);
      SH(2, dy*2, "(atau pasang EA v1.33+ dgn InpShadowMode=true → auto-discover)", clrSilver, false);
      for(int i = 3; i <= 9; i++) SH_DEL(i);
      ChartRedraw(chart);
      return;
   }

   //--- Cek apakah EA publish GV untuk magic efektif
   string gvBase    = StringFormat("HB_Shadow_%I64d", effMagic);
   string gvMirror  = gvBase + "_Mirror";
   if(!GlobalVariableCheck(gvMirror))
   {
      //--- v2.11: time-based throttle — log paling sering sekali per 60 detik.
      //    Sebelumnya boolean flag → 5 log dalam 8 detik (re-init + multi-instance).
      datetime now = TimeLocal();
      if(now - g_lastGvAbsentLog >= 60)
      {
         PrintFormat("ℹ️ GV shadow belum tersedia (%s) — akan muncul saat EA v1.29+ (InpShadowMode=true) jalan", gvMirror);
         g_lastGvAbsentLog = now;
      }
      g_shadowGvPresent = false;
      SH(1, dy,   "Shadow EA belum aktif (GV tidak ditemukan)", clrSilver, false);
      SH(2, dy*2, StringFormat("Cari: %s_Mirror", gvBase), clrSilver, false);
      SH(3, dy*3, "Pastikan EA v1.29+ dengan InpShadowMode=true", clrSilver, false);
      for(int i = 4; i <= 9; i++) SH_DEL(i);
      ChartRedraw(chart);
      return;
   }

   //--- v2.11: transisi absent→present — log "terhubung" sekali
   if(!g_shadowGvPresent)
   {
      PrintFormat("✅ Shadow Panel terhubung ke EA v1.29+ (magic=%I64d)", effMagic);
      g_shadowGvPresent = true;
      g_lastGvAbsentLog = 0;  // reset throttle: kalau GV hilang lagi, log absent segera
   }

   //--- Baca semua GV (publish setiap InpShadowRefreshTick tick oleh EA)
   double vMirror = 0, vPnL = 0, vTradeId = 0, vWins = 0, vLosses = 0;
   double vGrossP = 0, vGrossL = 0, vLastEntry = 0, vLastExit = 0, vInPos = 0;
   GlobalVariableGet(gvBase + "_Mirror",      vMirror);
   GlobalVariableGet(gvBase + "_PnL",          vPnL);
   GlobalVariableGet(gvBase + "_TradeId",      vTradeId);
   GlobalVariableGet(gvBase + "_Wins",         vWins);
   GlobalVariableGet(gvBase + "_Losses",       vLosses);
   GlobalVariableGet(gvBase + "_GrossProfit",  vGrossP);
   GlobalVariableGet(gvBase + "_GrossLoss",    vGrossL);
   GlobalVariableGet(gvBase + "_LastEntry",    vLastEntry);
   GlobalVariableGet(gvBase + "_LastExit",     vLastExit);
   GlobalVariableGet(gvBase + "_InPos",        vInPos);

   bool   mirrorOn = (vMirror != 0.0);
   bool   inPos    = (vInPos  != 0.0);
   int    wins     = (int)vWins;
   int    losses   = (int)vLosses;
   ulong  tradeId  = (ulong)vTradeId;
   int    totalC   = wins + losses;
   double wr       = (totalC > 0) ? (double)wins / totalC * 100.0 : 0.0;
   double pf       = (vGrossL > 0.0) ? (vGrossP / vGrossL) : 0.0;
   color  pnlClr   = (vPnL >= 0.0) ? InpColorContango : InpColorBackwardation;
   color  mirClr   = mirrorOn ? clrLime : clrSilver;
   color  posClr   = inPos ? clrYellow : clrSilver;

   SH(1, dy,   StringFormat("Mirror: %s",
                            mirrorOn ? "ON (paper+real)" : "OFF (paper-only)"), mirClr, true);
   SH(2, dy*2, StringFormat("vP/L  : %+.2f", vPnL), pnlClr, true);
   SH(3, dy*3, StringFormat("W/L   : %d / %d", wins, losses), clrYellow, false);
   SH(4, dy*4, StringFormat("WR    : %.1f%% | PF: %.2f", wr, pf), clrYellow, false);
   SH(5, dy*5, StringFormat("Gross : P=%.2f L=%.2f", vGrossP, vGrossL), clrSilver, false);
   SH(6, dy*6, StringFormat("InPos : %s", inPos ? "OPEN" : "FLAT"), posClr, false);
   SH(7, dy*7, StringFormat("Entry : %s",
          (vLastEntry > 0) ? TimeToString((datetime)(long)vLastEntry, TIME_DATE|TIME_MINUTES) : "-"),
          clrSilver, false);
   SH(8, dy*8, StringFormat("Exit  : %s",
          (vLastExit > 0) ? TimeToString((datetime)(long)vLastExit, TIME_DATE|TIME_MINUTES) : "-"),
          clrSilver, false);
   SH(9, dy*9, StringFormat("Trades: %I64u", tradeId), clrSilver, false);
   ChartRedraw(chart);
#undef SH_DEL
#undef SH
}

//+------------------------------------------------------------------+
//| VALIDASI KEY                                                     |
//+------------------------------------------------------------------+
bool ValidateKey()
{
   if(StringLen(InpSyncKey) < 1) return false;
   for(int i = 0; i < StringLen(InpSyncKey); i++)
   {
      ushort c = StringGetCharacter(InpSyncKey, i);
      bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                (c >= '0' && c <= '9') || c == '-' || c == '_';
      if(!ok) return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| NEW BAR DETECTION                                                |
//+------------------------------------------------------------------+
bool IsNewBar()
{
   datetime curBarTime = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(g_lastBarTime == 0)
   {
      g_lastBarTime = curBarTime;
      return false;
   }
   if(curBarTime != g_lastBarTime)
   {
      g_lastBarTime = curBarTime;
      g_barsElapsed++;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| AMBIL NAMA & DIGIT SIMBOL                                        |
//+------------------------------------------------------------------+
void GetSymbolLabels(string &mainSym, int &mainDg,
                     string &overlaySym, int &overlayDg)
{
   if(InpDataSource == DATA_LOCAL)
   {
      mainSym = g_localSymbol;    mainDg = g_localDigits;
      overlaySym = g_overlaySymbol; overlayDg = g_overlayDigits;
   }
   else
   {
      if(InpMySide == SIDE_MAIN)
      {
         mainSym = g_localSymbol;
         mainDg  = g_localDigits;
         overlaySym = g_haveRemote ? GetFixedStr(g_remote.symbol) : "?";
         overlayDg  = g_haveRemote ? g_remote.digits : g_localDigits;
      }
      else
      {
         mainSym = g_haveRemote ? GetFixedStr(g_remote.symbol) : "?";
         mainDg  = g_haveRemote ? g_remote.digits : g_localDigits;
         overlaySym = g_localSymbol;
         overlayDg  = g_localDigits;
      }
   }
}

//+------------------------------------------------------------------+
//| LOG SIGNAL                                                       |
//+------------------------------------------------------------------+
void LogSignal(string signalType, string mainAction, string overlayAction,
               double mainPrice, double overlayPrice, datetime t, string priceSrc = "")
{
   if(!InpLogSignals) return;
   string mainSym, overlaySym;
   int    mainDg, overlayDg;
   GetSymbolLabels(mainSym, mainDg, overlaySym, overlayDg);
   string timeStr = TimeToString(t, TIME_DATE | TIME_MINUTES);
   string srcTag = (StringLen(priceSrc) > 0) ? (" | src=" + priceSrc) : "";
   string msg = StringFormat("[%s] %s %s (@ %s) / %s %s (@ %s) | %s%s ===",
                             signalType,
                             mainAction, mainSym, DoubleToString(mainPrice, mainDg),
                             overlayAction, overlaySym, DoubleToString(overlayPrice, overlayDg),
                             timeStr, srcTag);
   Print(msg);
}

//+------------------------------------------------------------------+
//| SIGNAL DETECTION — Mean Reversion State Machine                  |
//+------------------------------------------------------------------+
void DetectSignalsClosedBar()
{
   if(!InpEnableSignals) return;
   datetime closedBarTime = iTime(_Symbol, PERIOD_CURRENT, 1);
   if(closedBarTime == 0) return;
   if(g_lastClosedBarTime == closedBarTime) return;
   if(g_barsElapsed < InpPipeWarmupBars)
   {
      g_lastClosedBarTime = closedBarTime;
      return;
   }
   if(!g_signalReady)
   {
      g_signalReady = true;
   }
   int rt = ArraySize(BasisBuffer);
   if(rt < 3)
   {
      g_lastClosedBarTime = closedBarTime;
      return;
   }
   int closedIdx     = rt - 2;
   int prevClosedIdx = rt - 3;
   double basisT    = BasisBuffer[closedIdx];
   double maT       = MABuffer[closedIdx];
   double upT       = UpperBandBuffer[closedIdx];
   double loT       = LowerBandBuffer[closedIdx];
   double basisPrev = BasisBuffer[prevClosedIdx];
   double maPrev    = MABuffer[prevClosedIdx];
   if(basisT == EMPTY_VALUE || maT == EMPTY_VALUE ||
      upT == EMPTY_VALUE || loT == EMPTY_VALUE ||
      basisPrev == EMPTY_VALUE || maPrev == EMPTY_VALUE)
      return;

   bool alreadySignaled = (g_lastSignalBarTime == closedBarTime);
   datetime now   = TimeCurrent();
   double mainP = 0.0, overP = 0.0;
   string priceSrc = "";
   if(InpDataSource == DATA_LOCAL)
   {
      double mClose[], oClose[];
      MqlRates mRt[], oRt[];
      ArraySetAsSeries(mClose, true);
      ArraySetAsSeries(oClose, true);
      ArraySetAsSeries(mRt, true);
      ArraySetAsSeries(oRt, true);
      int gotM = CopyClose(g_localSymbol,   PERIOD_CURRENT, 0, 2, mClose);
      int gotO = CopyClose(g_overlaySymbol, PERIOD_CURRENT, 0, 2, oClose);
      int gotMR = CopyRates(g_localSymbol,   PERIOD_CURRENT, 0, 2, mRt);
      int gotOR = CopyRates(g_overlaySymbol, PERIOD_CURRENT, 0, 2, oRt);
      if(gotM >= 2 && gotO >= 2 && gotMR >= 2 && gotOR >= 2 &&
         mRt[1].time == closedBarTime && oRt[1].time == closedBarTime)
      {
         mainP = mClose[1];
         overP = oClose[1];
         priceSrc = "CLOSE";
      }
      else
      {
         mainP = g_lastMainP;
         overP = g_lastOverlayP;
         priceSrc = "LIVE";
      }
   }
   else
   {
      double mClose[];
      ArraySetAsSeries(mClose, true);
      int gotM = CopyClose(g_localSymbol, PERIOD_CURRENT, 0, 2, mClose);
      if(gotM >= 2)
      {
         mainP = mClose[1];
         priceSrc = "CLOSE(local)+SNAPSHOT(peer)";
      }
      else
      {
         mainP = g_lastMainP;
         priceSrc = "LIVE+SNAPSHOT(peer)";
      }
      double peerBid = g_remoteFresh ? g_remote.bid : 0.0;
      double peerAsk = g_remoteFresh ? g_remote.ask : 0.0;
      bool   peerOK  = (peerBid > 0.0 && peerAsk > 0.0 && peerAsk >= peerBid);
      if(InpMySide == SIDE_MAIN)
         overP = peerOK ? OverlayPriceFrom(peerBid, peerAsk) : 0.0;
      else
      {
         double peerMainP = peerOK ? MainPriceFrom(peerBid, peerAsk) : 0.0;
         double tmpOverP  = mainP;
         mainP = peerMainP;
         overP = tmpOverP;
      }
   }

   if(g_armedSell) g_armedSellBarsAgo++;
   if(g_armedBuy)  g_armedBuyBarsAgo++;

   bool transitionDone = false;

   //=== SELL SIDE ===
   if(g_inSellPos)
   {
      bool crossUpMA_Short = (basisPrev < maPrev) && (basisT >= maT);
      if(crossUpMA_Short)
      {
         g_inSellPos = false;
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
         g_cooldownBarsLeft  = g_effCooldownBars;
         g_cooldownStartedBar = closedBarTime;
         g_lastSignalBarTime = closedBarTime;
         g_lastSignalText  = "EXIT SELL";
         g_lastSignalColor = clrGold;
         LogSignal("EXIT SIGNAL", "SELL", "BUY", mainP, overP, now, priceSrc);
         transitionDone = true;
      }
   }
   else if(!transitionDone)
   {
      if(g_armedSellExpired && (basisT <= upT || basisT <= maT))
         g_armedSellExpired = false;
      if(g_armedSell && InpArmedExpiryBars > 0 &&
         g_armedSellBarsAgo > InpArmedExpiryBars)
      {
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
         g_armedSellExpired = true;
      }
      if(g_armedSell && basisT <= maT)
      {
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
      }
      if(basisT > upT && basisT > maT && !g_armedSellExpired)
      {
         if(!g_armedSell)
         {
            g_armedSell = true;
            g_armedSellBarsAgo = 0;
            g_armedSellBarTime = closedBarTime;
            g_lastSellUpper = upT;
         }
      }
      bool crossDownUpper = (basisPrev >= UpperBandBuffer[prevClosedIdx]) &&
                            (basisT  <  upT);
      if(g_armedSell && !alreadySignaled && !transitionDone &&
         g_armedSellBarsAgo >= g_effConfirmationBars &&
         g_cooldownBarsLeft == 0 && !g_inBuyPos &&
         crossDownUpper && basisT > maT &&
         PriceModeAllowsEntry(true))
      {
         g_inSellPos = true;
         g_armedSell = false;
         g_armedSellBarsAgo = 0;
         g_lastSignalBarTime = closedBarTime;
         g_lastSignalText  = "ENTRY SELL";
         g_lastSignalColor = InpColorBackwardation;
         LogSignal("ENTRY SIGNAL", "BUY", "SELL", mainP, overP, now, priceSrc);
         transitionDone = true;
      }
   }

   //=== BUY SIDE ===
   if(g_inBuyPos)
   {
      bool crossDownMA_Long = (basisPrev > maPrev) && (basisT <= maT);
      if(crossDownMA_Long)
      {
         g_inBuyPos = false;
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
         g_cooldownBarsLeft  = g_effCooldownBars;
         g_cooldownStartedBar = closedBarTime;
         g_lastSignalBarTime = closedBarTime;
         g_lastSignalText  = "EXIT BUY";
         g_lastSignalColor = clrGold;
         LogSignal("EXIT SIGNAL", "BUY", "SELL", mainP, overP, now, priceSrc);
         transitionDone = true;
      }
   }
   else if(!transitionDone)
   {
      if(g_armedBuyExpired && (basisT >= loT || basisT >= maT))
         g_armedBuyExpired = false;
      if(g_armedBuy && InpArmedExpiryBars > 0 &&
         g_armedBuyBarsAgo > InpArmedExpiryBars)
      {
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
         g_armedBuyExpired = true;
      }
      if(g_armedBuy && basisT >= maT)
      {
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
      }
      if(basisT < loT && basisT < maT && !g_armedBuyExpired)
      {
         if(!g_armedBuy)
         {
            g_armedBuy = true;
            g_armedBuyBarsAgo = 0;
            g_armedBuyBarTime = closedBarTime;
            g_lastBuyLower = loT;
         }
      }
      bool crossUpLower = (basisPrev <= LowerBandBuffer[prevClosedIdx]) &&
                          (basisT  >  loT);
      if(g_armedBuy && !alreadySignaled && !transitionDone &&
         g_armedBuyBarsAgo >= g_effConfirmationBars &&
         g_cooldownBarsLeft == 0 && !g_inSellPos &&
         crossUpLower && basisT < maT &&
         PriceModeAllowsEntry(false))
      {
         g_inBuyPos = true;
         g_armedBuy = false;
         g_armedBuyBarsAgo = 0;
         g_lastSignalBarTime = closedBarTime;
         g_lastSignalText  = "ENTRY BUY";
         g_lastSignalColor = InpColorContango;
         LogSignal("ENTRY SIGNAL", "SELL", "BUY", mainP, overP, now, priceSrc);
         transitionDone = true;
      }
   }

   if(g_cooldownBarsLeft > 0 && g_cooldownStartedBar != closedBarTime)
   {
      g_cooldownBarsLeft--;
   }
   g_lastClosedBarTime = closedBarTime;

   if(g_armedSell)
   {
      g_armedText  = "ARMED SELL (" + IntegerToString(g_armedSellBarsAgo) + "bar)";
      g_armedColor = clrOrange;
   }
   else if(g_armedBuy)
   {
      g_armedText  = "ARMED BUY (" + IntegerToString(g_armedBuyBarsAgo) + "bar)";
      g_armedColor = clrOrange;
   }
   else if(g_cooldownBarsLeft > 0)
   {
      g_armedText  = "COOLDOWN (" + IntegerToString(g_cooldownBarsLeft) + "bar)";
      g_armedColor = clrSilver;
   }
   else
      g_armedText = "";
}

//+------------------------------------------------------------------+
//| LOOP UTAMA                                                       |
//+------------------------------------------------------------------+
void ProcessBasis()
{
   static ulong lastLoopUs = 0;
   ulong nowUs = GetMicrosecondCount();
   if(nowUs - lastLoopUs < LOOP_MIN_INTERVAL_US) return;
   lastLoopUs = nowUs;

   IsNewBar();

   if(InpDataSource == DATA_PIPE)
   {
      MqlTick t;
      bool haveTick = SymbolInfoTick(g_localSymbol, t);
      if(haveTick) WriteMyData(t, false);
      static bool prevSrvConn = false, prevCliConn = false;
      bool cliConn = (g_cliHandle != INVALID_HANDLE_VALUE);
      if(g_srvConnected != prevSrvConn || cliConn != prevCliConn)
      {
         prevSrvConn = g_srvConnected;
         prevCliConn = cliConn;
         if(haveTick) WriteMyData(t, true);
      }
      g_remoteFresh = ReadRemote();
   }

   double b, mp, op;
   if(GetBasis(b, mp, op))
   {
      g_lastBasis = b;
      g_lastMainP = mp;
      g_lastOverlayP = op;
      g_lastBasisValid = true;
   }
   else
      g_lastBasisValid = false;

   if(g_lastBasisValid && InpRenderMode != RENDER_PLOT)
   {
      static ulong lastSampleMs = 0;
      ulong nowMs = GetTickCount64();
      int   stepMs = MathMax(1, InpChartSampleSec) * 1000;
      if(nowMs - lastSampleMs >= (ulong)stepMs)
      {
         PushSample(TimeCurrent(), g_lastBasis);
         lastSampleMs = nowMs;
      }
   }

   if(InpRenderMode != RENDER_OBJECT) UpdateFormingBar();

   DetectSignalsClosedBar();

   if(TimeCurrent() - g_lastPanelUpdate >= 1)
   {
      g_lastPanelUpdate = TimeCurrent();
      int rd;
      if(InpDataSource == DATA_LOCAL) rd = g_overlayDigits;
      else if(g_remoteFresh)          rd = g_remote.digits;
      else                            rd = g_localDigits;
      if(rd <= 0) rd = g_localDigits;
      g_dispDigits = InpUsePercentage ? 4 : MathMax(g_localDigits, rd);
      IndicatorSetInteger(INDICATOR_DIGITS, g_dispDigits);
      if(InpShowPanel)
      {
         int selfWin = SelfWindow();
         if(InpPanelTarget == PANEL_MAIN || InpPanelTarget == PANEL_BOTH)
            DrawPanelOn(ChartID(), 0, (InpPanelTarget == PANEL_BOTH) ? "MAIN" : "");
         if((InpPanelTarget == PANEL_WINDOW || InpPanelTarget == PANEL_BOTH) && selfWin >= 0)
            DrawPanelOn(ChartID(), selfWin, (InpPanelTarget == PANEL_BOTH) ? "WIN" : "");
         //--- v2.10: Shadow panel (baca GV dari EA v1.27+)
         if(InpShowShadowPanel)
         {
            if(InpPanelTarget == PANEL_MAIN || InpPanelTarget == PANEL_BOTH)
               UpdateShadowPanel(ChartID(), 0, (InpPanelTarget == PANEL_BOTH) ? "MAIN" : "");
            if((InpPanelTarget == PANEL_WINDOW || InpPanelTarget == PANEL_BOTH) && selfWin >= 0)
               UpdateShadowPanel(ChartID(), selfWin, (InpPanelTarget == PANEL_BOTH) ? "WIN" : "");
         }
      }
      UpdateScale();
      if(g_lastBasisValid) UpdateCurVal(g_lastBasis);
      ChartRedraw(ChartID());
   }
}

//+------------------------------------------------------------------+
//| EXPIRATION CHECK                                                 |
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
//| INISIALISASI                                                     |
//+------------------------------------------------------------------+
int OnInit()
{
   //--- EXPIRATION CHECK
   if(!CheckExpiration())
      return INIT_FAILED;

   g_prefix = "HBInd_" + IntegerToString(ChartID()) + "_" +
              IntegerToString(GetTickCount()) + "_";
   g_localBroker = AccountInfoString(ACCOUNT_COMPANY);
   if(StringLen(g_localBroker) == 0)
      g_localBroker = TerminalInfoString(TERMINAL_COMPANY);
   g_localCcy    = AccountInfoString(ACCOUNT_CURRENCY);
   g_localLogin  = AccountInfoInteger(ACCOUNT_LOGIN);

   g_localSymbol = (InpMainSymbol == "") ? _Symbol : InpMainSymbol;
   if(!SymbolSelect(g_localSymbol, true))
   {
      PrintFormat("❌ Simbol utama '%s' tidak ditemukan", g_localSymbol);
      return INIT_FAILED;
   }
   g_localDigits = (int)SymbolInfoInteger(g_localSymbol, SYMBOL_DIGITS);
   if(g_localDigits <= 0) g_localDigits = _Digits;

   if(InpDataSource == DATA_LOCAL)
   {
      g_overlaySymbol = InpOverlaySymbol;
      if(g_overlaySymbol == "")
      {
         PrintFormat("❌ InpOverlaySymbol wajib diisi di mode DATA_LOCAL");
         return INIT_FAILED;
      }
      if(g_overlaySymbol == g_localSymbol)
      {
         PrintFormat("❌ Main & Overlay tidak boleh sama");
         return INIT_FAILED;
      }
      if(!SymbolSelect(g_overlaySymbol, true))
      {
         PrintFormat("❌ Simbol overlay '%s' tidak ditemukan", g_overlaySymbol);
         return INIT_FAILED;
      }
      g_overlayDigits = (int)SymbolInfoInteger(g_overlaySymbol, SYMBOL_DIGITS);
      if(g_overlayDigits <= 0) g_overlayDigits = _Digits;
   }
   else
   {
      if(!ValidateKey()) return INIT_PARAMETERS_INCORRECT;
      if(InpChartSampleSec < 1) return INIT_PARAMETERS_INCORRECT;
      BasisData probe;
      ZeroMemory(probe);
      uchar probeBytes[];
      if(!StructToCharArray(probe, probeBytes, 0) || ArraySize(probeBytes) == 0)
         return INIT_FAILED;
      g_dataSize = ArraySize(probeBytes);
      string roleLetter = (InpMySide == SIDE_MAIN) ? "M" : "O";
      string peerLetter = (InpMySide == SIDE_MAIN) ? "O" : "M";
      g_srvPipeName = FH_PIPE_PREFIX + InpSyncKey + "_" + roleLetter;
      g_cliPipeName = FH_PIPE_PREFIX + InpSyncKey + "_" + peerLetter;
      if(!CreateServerPipeCore(true))
         PrintFormat("⚠️ Pipe server belum jadi");
      ArrayResize(g_rxBuffer, 0);
      g_rxSize = 0;
      g_haveRemote = false;
      g_remoteFresh = false;
      g_peerSeqInit = false;
      g_peerLastSeq = 0;
      g_peerGapCount = 0;
      g_peerGapEvents = 0;
      g_gapWinLost = 0;
      g_gapWinEvents = 0;
      g_lastGapLogMs = 0;
      g_lastRxSeq = 0;
      ZeroMemory(g_remoteLatest);
      ZeroMemory(g_remote);
      if(InpMySide == SIDE_MAIN)
         g_peerExpectedSymbol = InpOverlaySymbol;
      else
         g_peerExpectedSymbol = InpOverlaySymbol;
      HousekeepingClient();
   }

   g_mPeriod = MathMax(2, InpMAPeriod);
   g_cap     = MathMax(InpMaxSamples, g_mPeriod + 10);
   if(g_cap > 7200) g_cap = 7200;

   g_effQuantileWindow  = (InpQuantileWindow  < 5) ? 5 : InpQuantileWindow;
   g_effVolFastPeriod   = (InpVolFastPeriod   < 2) ? 2 : InpVolFastPeriod;
   g_effVolSlowPeriod   = (InpVolSlowPeriod <= g_effVolFastPeriod)
                          ? g_effVolFastPeriod + 1 : InpVolSlowPeriod;
   if(g_effQuantileWindow > g_cap) g_effQuantileWindow = g_cap;
   if(g_effVolFastPeriod > g_cap)  g_effVolFastPeriod  = g_cap;
   if(g_effVolSlowPeriod > g_cap)  g_effVolSlowPeriod  = g_cap;
   if(g_mPeriod > g_cap)           g_mPeriod           = g_cap;

   if(InpAdaptiveBeta < 0.0)
   {
      PrintFormat("⚠️ InpAdaptiveBeta negatif → nonaktif");
   }
   g_effUpperQuantile   = (InpUpperQuantile <= 0.5 || InpUpperQuantile >= 1.0) ? 0.95 : InpUpperQuantile;
   g_effLowerQuantile   = (InpLowerQuantile <= 0.0 || InpLowerQuantile >= 0.5) ? 0.05 : InpLowerQuantile;
   g_effCooldownBars    = (InpCooldownBars < 0) ? 0 : InpCooldownBars;
   g_effConfirmationBars= (InpConfirmationBars < 1) ? 1 : InpConfirmationBars;

   int cap = MathMax(2, g_mPeriod);
   if(InpMinValidSamples < 0 || InpMinValidSamples > cap)
      return INIT_PARAMETERS_INCORRECT;
   g_effMinValidSamples = InpMinValidSamples;

   if(InpBandMultiplier <= 0.0) return INIT_PARAMETERS_INCORRECT;
   if(InpAdaptiveKMin <= 0.0)   return INIT_PARAMETERS_INCORRECT;
   if(InpAdaptiveKMax < InpAdaptiveKMin) return INIT_PARAMETERS_INCORRECT;
   if(InpAdaptiveBeta < 0.0)    return INIT_PARAMETERS_INCORRECT;
   if(InpMaxDataDelay < 0)      return INIT_PARAMETERS_INCORRECT;
   if(InpMaxTickAgeSec < 0)     return INIT_PARAMETERS_INCORRECT;
   if(InpMaxTickDeltaMs < 0)    return INIT_PARAMETERS_INCORRECT;
   if(InpClockSkewTolSec < 0)   return INIT_PARAMETERS_INCORRECT;
   if(InpHistoryBars < 0)       return INIT_PARAMETERS_INCORRECT;
   if(InpArmedExpiryBars < 0)   return INIT_PARAMETERS_INCORRECT;

   ArrayResize(g_bRing,   g_cap); ArrayInitialize(g_bRing,   0.0);
   ArrayResize(g_maRing,  g_cap); ArrayInitialize(g_maRing,  0.0);
   ArrayResize(g_upRing,  g_cap); ArrayInitialize(g_upRing,  0.0);
   ArrayResize(g_dnRing,  g_cap); ArrayInitialize(g_dnRing,  0.0);
   ArrayResize(g_tRing,   g_cap); ArrayInitialize(g_tRing,   0);
   ArrayResize(g_maValid, g_cap); ArrayInitialize(g_maValid, false);
   ArrayResize(g_bValid,  g_cap); ArrayInitialize(g_bValid,  false);
   g_sampleSeq = 0;

   SetIndexBuffer(0, BasisBuffer,     INDICATOR_DATA);
   SetIndexBuffer(1, ColorBuffer,     INDICATOR_COLOR_INDEX);
   SetIndexBuffer(2, MABuffer,        INDICATOR_DATA);
   SetIndexBuffer(3, UpperBandBuffer, INDICATOR_DATA);
   SetIndexBuffer(4, LowerBandBuffer, INDICATOR_DATA);
   PlotIndexSetDouble(0, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetDouble(1, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetDouble(2, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetDouble(3, PLOT_EMPTY_VALUE, EMPTY_VALUE);
   PlotIndexSetInteger(0, PLOT_COLOR_INDEXES, 2);
   PlotIndexSetInteger(0, PLOT_LINE_WIDTH, InpLineWidth);
   PlotIndexSetInteger(0, PLOT_LINE_COLOR, 0, InpColorContango);
   PlotIndexSetInteger(0, PLOT_LINE_COLOR, 1, InpColorBackwardation);
   PlotIndexSetInteger(1, PLOT_LINE_COLOR, 0, InpMAColor);
   PlotIndexSetInteger(1, PLOT_LINE_WIDTH, 1);
   PlotIndexSetInteger(2, PLOT_LINE_COLOR, 0, InpResistanceColor);
   PlotIndexSetInteger(2, PLOT_LINE_WIDTH, 1);
   PlotIndexSetInteger(2, PLOT_LINE_STYLE, BandLineStyle());
   PlotIndexSetInteger(3, PLOT_LINE_COLOR, 0, InpSupportColor);
   PlotIndexSetInteger(3, PLOT_LINE_WIDTH, 1);
   PlotIndexSetInteger(3, PLOT_LINE_STYLE, BandLineStyle());
   IndicatorSetString(INDICATOR_SHORTNAME,
                      "HybridBasis(" + (InpDataSource == DATA_LOCAL ? "LOCAL" : "PIPE") + ")");
   IndicatorSetInteger(INDICATOR_LEVELS, 1);
   IndicatorSetDouble(INDICATOR_LEVELVALUE, 0, 0.0);
   IndicatorSetString(INDICATOR_LEVELTEXT, 0, "Parity");
   IndicatorSetInteger(INDICATOR_LEVELCOLOR, 0, clrGray);
   IndicatorSetInteger(INDICATOR_LEVELSTYLE, 0, STYLE_DOT);
   g_firstLiveIndex = -1;
   g_lastBasisValid = false;

   g_signalReady = false;
   g_barsElapsed = 0;
   g_lastBarTime = 0;
   g_lastClosedBarTime = 0;
   g_armedSell = false;
   g_armedSellBarTime = 0;
   g_armedSellBarsAgo = 0;
   g_inSellPos = false;
   g_lastSellUpper = 0.0;
   g_armedSellExpired = false;
   g_armedBuy = false;
   g_armedBuyBarTime = 0;
   g_armedBuyBarsAgo = 0;
   g_inBuyPos = false;
   g_lastBuyLower = 0.0;
   g_armedBuyExpired = false;
   g_cooldownBarsLeft = 0;
   g_cooldownStartedBar = 0;
   g_lastSignalBarTime = 0;
   g_lastSignalText = "";
   g_lastSignalColor = clrSilver;
   g_armedText = "";
   g_armedColor = clrSilver;
   g_closedMainP = 0.0;
   g_closedOverlayP = 0.0;
   g_closedBarTime = 0;
   EventSetMillisecondTimer(100);

   //--- v2.11: validasi awal GV shadow dipindahkan ke UpdateShadowPanel
   //    (throttled — log sekali saat absent, log sekali saat transisi present).
   //    v2.12: bila InpShadowMagic=0, IND auto-discover dari marker GV chart-id
   //    (publish EA v1.33+ saat InpShadowMode=true). Pesan OnInit jadi informatif,
   //    bukan error.
   if(InpShowShadowPanel)
   {
      if(InpShadowMagic == 0)
         PrintFormat("🎭 Shadow Panel: InpShadowMagic=0 → auto-discover dari EA v1.33+ (aktifkan InpShadowMode di EA). Atau set manual InpShadowMagic.");
   }

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| DEINIT                                                           |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   CloseServerPipe();
   CloseClientHandle();
   ObjectsDeleteAll(0, g_prefix, -1, -1);
   Comment("");
}

//+------------------------------------------------------------------+
//| ONCALCULATE                                                      |
//+------------------------------------------------------------------+
int OnCalculate(const int rates_total,
                const int prev_calculated,
                const datetime &time[],
                const double &open[],
                const double &high[],
                const double &low[],
                const double &close[],
                const long &tick_volume[],
                const long &volume[],
                const int &spread[])
{
   if(rates_total < 1) return(0);

   if(prev_calculated == 0)
   {
      ArrayInitialize(BasisBuffer,     EMPTY_VALUE);
      ArrayInitialize(ColorBuffer,     0.0);
      ArrayInitialize(MABuffer,        EMPTY_VALUE);
      ArrayInitialize(UpperBandBuffer, EMPTY_VALUE);
      ArrayInitialize(LowerBandBuffer, EMPTY_VALUE);
      g_fillAttempts = 0;
      g_fillSucceeded = false;
      g_lastFillAttemptMs = 0;
      g_histStatus = (InpDataSource == DATA_PIPE) ? HIST_LIVEONLY : HIST_LOADING;
      bool filled = false;
      if(InpDataSource == DATA_LOCAL)
         filled = FillLocalHistory(rates_total, time);
      if(filled)
      {
         g_firstLiveIndex = 0;
         g_fillSucceeded  = true;
      }
      else
         g_firstLiveIndex = rates_total - 1;
   }
   else if(InpDataSource == DATA_LOCAL && InpFillLocalHistory && !g_fillSucceeded)
   {
      ulong nowMs = GetTickCount64();
      if(nowMs - g_lastFillAttemptMs >= 2000 && g_fillAttempts < 30)
      {
         g_fillAttempts++;
         g_lastFillAttemptMs = nowMs;
         bool ok = FillLocalHistory(rates_total, time);
         if(ok)
         {
            g_fillSucceeded  = true;
            g_firstLiveIndex = 0;
         }
         else if(g_fillAttempts >= 30)
            g_histStatus = HIST_LIVEONLY;
      }
   }

   ProcessBasis();
   return(rates_total);
}

//+------------------------------------------------------------------+
//| ONTIMER                                                          |
//+------------------------------------------------------------------+
void OnTimer()
{
   ProcessBasis();
}
//+------------------------------------------------------------------+
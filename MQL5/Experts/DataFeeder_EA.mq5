//+------------------------------------------------------------------+
//|                                                DataFeeder_EA.mq5 |
//|                                       Copyright 2026, Agus Paijo |
//|                                             https://www.mql5.com |
//+------------------------------------------------------------------+
#property copyright   "Copyright 2026, Agus Paijo"
#property link        "https://wa.me/6287751115999"
#property version     "1.00"
#property description "HybridBasis DataFeeder - append tick ke CSV utk bridge Python (Fase 3a)."
#property description "1 baris per tick: time_msc,bid,ask,vol. Pasang di chart TERPISAH dgn simbol"
#property description "yang sama (1 EA per chart). Tanpa trading, tanpa pipe - murni logger."

//+------------------------------------------------------------------+
//| EXPIRED DATE PROTECTION - konvensi keluarga HybridBasis          |
//+------------------------------------------------------------------+
#define EXPIRED_DATE_STRING  "2026.12.31 23:59"

//--- konstanta feeder
#define FEED_HEADER          "time_msc,bid,ask,vol"
#define FEED_RETRY_OPEN_MS   1000      // retry buka file bila handle invalid
#define FEED_LOG_THROTTLE_MS 10000     // throttle log error (anti spam)
#define FEED_SIZE_CHECK_MS   5000      // interval cek ukuran file utk rotasi

//+------------------------------------------------------------------+
//| INPUT                                                            |
//+------------------------------------------------------------------+
input group "===== DATA FEEDER ====="
// path CSV relatif terhadap MQL5\Files\ (folder induk dibuat otomatis)
input string InpOutFile      = "HB_Bridge/tick.csv";
// tulis header "time_msc,bid,ask,vol" bila file baru/kosong
input bool   InpWriteHeader  = true;
// true = skip tick dgn bid/ask sama (hemat ruang; false = semua tick)
input bool   InpOnlyChanged  = false;
// rotasi bila ukuran > MB (0 = tanpa rotasi); arsip = <file>.<yyyymmdd>_<hhmm>.csv
input double InpRotateMB     = 64;
// flush ke disk tiap N tick (1 = paling segar utk tail Python; naikkan utk tick rate tinggi)
input int    InpFlushEvery   = 1;

//+------------------------------------------------------------------+
//| GLOBAL STATE                                                     |
//+------------------------------------------------------------------+
int    g_h                = INVALID_HANDLE;  // handle CSV (keep-open selama EA hidup)
double g_lastBid          = 0.0;
double g_lastAsk          = 0.0;
bool   g_haveLast         = false;
ulong  g_ticksWritten     = 0;               // jumlah baris sukses ditulis
ulong  g_rotCount         = 0;               // jumlah rotasi
int    g_errStreak        = 0;               // streak tulis gagal
int    g_flushCounter     = 0;
int    g_flushEvery       = 1;               // clamp InpFlushEvery >= 1
long   g_rotateLimitBytes = 0;               // 0 = tanpa rotasi
ulong  g_lastRetryMs      = 0;
ulong  g_lastErrLogMs     = 0;
ulong  g_lastSizeCheckMs  = 0;

//+------------------------------------------------------------------+
//| EXPIRATION CHECK - panggil di awal OnInit()                      |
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
//| Buat folder induk bertingkat (FolderCreate tidak recursive)      |
//|   "HB_Bridge/tick.csv" -> buat "HB_Bridge". Idempotent: gagal    |
//|   bila folder sudah ada -> diabaikan.                            |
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
      if(p <= 0) break;   // tidak ada separator lagi / di posisi 0
      string sub = StringSubstr(path, 0, p);
      if(StringFind(sub, ":") < 0)
         FolderCreate(sub, 0);
      pos = p + 1;
   }
}

//+------------------------------------------------------------------+
//| Buka (atau buka ulang) file CSV append-safe                      |
//|   FILE_READ|FILE_WRITE = buat bila belum ada, TIDAK truncate.    |
//|   Header hanya ditulis bila file masih 0 byte (append semantics).|
//+------------------------------------------------------------------+
bool FeederOpenFile(bool verbose)
{
   if(g_h != INVALID_HANDLE)
   {
      FileFlush(g_h);
      FileClose(g_h);
      g_h = INVALID_HANDLE;
   }
   g_h = FileOpen(InpOutFile, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI |
                  FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(g_h == INVALID_HANDLE)
   {
      if(verbose)
         PrintFormat("❌ Feeder: FileOpen GAGAL | %s | err=%d (folder ada & path relatif?)",
                     InpOutFile, GetLastError());
      return false;
   }
   FileSeek(g_h, 0, SEEK_END);
   if(FileTell(g_h) == 0 && InpWriteHeader)
      FileWriteString(g_h, FEED_HEADER + "\n");
   return true;
}

//+------------------------------------------------------------------+
//| Rotasi: tutup -> arsip <file>.<yyyymmdd>_<hhmm>.csv -> buka ulang|
//|   FileMove bisa GAGAL bila Python masih pegang handle read       |
//|   (tanpa FILE_SHARE_DELETE) -> dicoba lagi otomatis di cek       |
//|   ukuran berikutnya (tiap FEED_SIZE_CHECK_MS).                   |
//+------------------------------------------------------------------+
void FeederRotate()
{
   FileFlush(g_h);
   FileClose(g_h);
   g_h = INVALID_HANDLE;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   string arch = StringFormat("%s.%04d%02d%02d_%02d%02d.csv",
                              InpOutFile, dt.year, dt.mon, dt.day, dt.hour, dt.min);
   if(!FileMove(InpOutFile, 0, arch, FILE_REWRITE))
   {
      ulong nowMs = GetTickCount64();
      if(nowMs - g_lastErrLogMs >= FEED_LOG_THROTTLE_MS)
      {
         PrintFormat("⚠️ Feeder: arsip GAGAL (Python pegang file? retry otomatis) | %s -> %s | err=%d",
                     InpOutFile, arch, GetLastError());
         g_lastErrLogMs = nowMs;
      }
   }
   else
   {
      g_rotCount++;
      PrintFormat("♻️ Feeder: rotasi #%I64u | arsip=%s", g_rotCount, arch);
   }
   FeederOpenFile(false);   // buka ulang: file baru + header
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   //--- EXPIRATION CHECK
   if(!CheckExpiration())
      return INIT_FAILED;

   //--- validasi path: wajib relatif (tetap di sandbox MQL5\Files\)
   if(InpOutFile == "")
   {
      PrintFormat("❌ InpOutFile kosong");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(StringFind(InpOutFile, ":") >= 0 || StringFind(InpOutFile, "..") >= 0)
   {
      PrintFormat("❌ InpOutFile harus relatif terhadap MQL5\\Files\\ (tanpa drive / '..'): %s",
                  InpOutFile);
      return INIT_PARAMETERS_INCORRECT;
   }

   g_flushEvery       = MathMax(1, InpFlushEvery);
   g_rotateLimitBytes = (InpRotateMB > 0.0) ? (long)(InpRotateMB * 1024.0 * 1024.0) : 0;

   //--- folder induk + buka file (keep-open; gate kegagalan = FileOpen)
   CreatePathDirs(InpOutFile);
   ResetLastError();
   if(!FeederOpenFile(true))
   {
      PrintFormat("❌ DataFeeder init GAGAL | err=%d", GetLastError());
      return INIT_FAILED;
   }

   PrintFormat("✅ DataFeeder v1.00 init | sym=%s | file=%s | onlyChanged=%s | rotate=%s | flush=%d",
               _Symbol, InpOutFile, (InpOnlyChanged ? "Y" : "N"),
               (g_rotateLimitBytes > 0 ? StringFormat("%.0fMB", InpRotateMB) : "off"),
               g_flushEvery);
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| Expert tick function - append 1 baris CSV per tick               |
//+------------------------------------------------------------------+
void OnTick()
{
   //--- handle invalid (tulis gagal sebelumnya) -> retry open berkala
   if(g_h == INVALID_HANDLE)
   {
      ulong nowMs = GetTickCount64();
      if(g_lastRetryMs != 0 && (nowMs - g_lastRetryMs) < FEED_RETRY_OPEN_MS) return;
      g_lastRetryMs = nowMs;
      if(!FeederOpenFile(g_ticksWritten == 0))
      {
         if(nowMs - g_lastErrLogMs >= FEED_LOG_THROTTLE_MS)
         {
            PrintFormat("⚠️ Feeder: buka ulang GAGAL | %s | err=%d", InpOutFile, GetLastError());
            g_lastErrLogMs = nowMs;
         }
         return;
      }
   }

   //--- ambil tick simbol chart (feeder = simbol lokal chart)
   MqlTick t;
   if(!SymbolInfoTick(_Symbol, t)) return;

   //--- dedup opsional: skip tick dgn harga sama
   if(InpOnlyChanged && g_haveLast && t.bid == g_lastBid && t.ask == g_lastAsk) return;

   //--- format 1 baris: time_msc,bid,ask,vol (ANSI, LF)
   string line = StringFormat("%I64d,%s,%s,%s\n",
                              (long)t.time_msc,
                              DoubleToString(t.bid,  _Digits),
                              DoubleToString(t.ask,  _Digits),
                              DoubleToString(t.volume_real, 2));
   uint expect  = (uint)StringLen(line);
   uint written = FileWriteString(g_h, line);
   if(written != expect)
   {
      //--- tulis gagal (file dipindah/dihapus manual, disk penuh) -> tutup,
      //    buka ulang di tick berikutnya (retry di-guard FEED_RETRY_OPEN_MS)
      g_errStreak++;
      ulong nowMs = GetTickCount64();
      if(nowMs - g_lastErrLogMs >= FEED_LOG_THROTTLE_MS)
      {
         PrintFormat("⚠️ Feeder: tulis GAGAL | written=%u expect=%u | err=%d | streak=%d | %s",
                     written, expect, GetLastError(), g_errStreak, InpOutFile);
         g_lastErrLogMs = nowMs;
      }
      FileClose(g_h);
      g_h = INVALID_HANDLE;
      return;
   }
   g_errStreak = 0;
   g_ticksWritten++;
   g_lastBid  = t.bid;
   g_lastAsk  = t.ask;
   g_haveLast = true;

   //--- flush berkala (FileFlush -> Python tail langsung lihat baris baru)
   g_flushCounter++;
   if(g_flushCounter >= g_flushEvery)
   {
      FileFlush(g_h);
      g_flushCounter = 0;
   }

   //--- rotasi berdasarkan ukuran (cek di-throttle FEED_SIZE_CHECK_MS)
   if(g_rotateLimitBytes > 0)
   {
      ulong nowMs = GetTickCount64();
      if(nowMs - g_lastSizeCheckMs >= FEED_SIZE_CHECK_MS)
      {
         g_lastSizeCheckMs = nowMs;
         if(FileSize(g_h) > (ulong)g_rotateLimitBytes)
            FeederRotate();
      }
   }
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_h != INVALID_HANDLE)
   {
      FileFlush(g_h);
      FileClose(g_h);
      g_h = INVALID_HANDLE;
   }
   PrintFormat("🛑 DataFeeder stop | ticks=%I64u | rotasi=%I64u | %s",
               g_ticksWritten, g_rotCount, InpOutFile);
}
//+------------------------------------------------------------------+

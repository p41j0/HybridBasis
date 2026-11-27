# SPEK Fase 3a — EA v1.38 "EXTERNAL BRAIN" + DataFeeder_EA.mq5

**Versi spek**: 1.0 — 2026-11-19
**Basis kode**: HybridBasis_EA **v1.37** (3604 baris, fix Anis-Lloyd terkompilasi 0 err/0 warn)
**Sumber**: proposal porting Python (§3.4) + 5 koreksi terverifikasi terhadap kode (packet 104B, SRV_MAX_RETRIES, Anis-Lloyd, HB3_CMD_STATE dead code, shadow state v2)
**Status**: SPESIFIKASI — belum ada perubahan kode. Implementasi menyusul setelah review.

---

## 0. Prinsip desain (5 aturan yang mengikat semua keputusan di bawah)

1. **Default-off = bit-identik.** `InpUseExternalBrain=false` → perilaku & equity curve v1.37 identik 100%. Nol file, nol timer, nol pipe baru dibuat.
2. **EA = eksekutor pasif + hard fail-safe.** Keputusan entry/exit milik brain. EA HANYA memegang stop-loss struktural (P1 z-stop), gate risiko (P4 aggregate), gate likuiditas (P5), dan emergency close. Tidak ada jalur kedua yang bisa "berdebat" dengan brain saat brain sehat.
3. **Satu otoritas per mode.** Saat brain fresh → brain yang memutuskan exit (cross-MA exit lokal DINONAKTIFKAN agar tidak double-decision). Saat brain stale/mati → otoritas kembali ke FSM lokal secara bertahap (degradation ladder).
4. **Transport file = jalur keselamatan, pipe = jalur perintah.** Heartbeat & state lewat FILE (tetap hidup walau pipe putus), perintah OPEN/CLOSE lewat NAMED PIPE (latensi <1ms). Mode EA = f(umur heartbeat, status pipe).
5. **Kontrak wire eksplisit & berversi.** Packet EXT versi sendiri (v4, 160 byte) di pipe sendiri — EA↔EA v3 (104 byte) **tidak disentuh sama sekali**, jadi tidak ada trap upgrade serentak.

---

## 1. Komponen & topologi file (koreksi diagram proposal)

### 1.1 Koreksi penting terhadap proposal §3.1

Proposal menggambar satu folder bersama `MQL5/Files/HB_Bridge/`. Faktanya **tiap terminal punya folder data sendiri** (2 terminal = 2 data folder terpisah). Nama pipe juga **global satu mesin**. Konsekuensi koreksi:

| Isu proposal | Koreksi di spek ini |
|---|---|
| Pipe `MQL5_HB3_<key>_EXT` di 2 terminal dgn SyncKey sama | **Collision** (namespace pipe = machine-global). Pipe EXT pakai suffix role: `MQL5_HB3_<key>_<M\|O>_EXT` |
| Satu "Shared file bridge dir" | Tiap terminal punya `MQL5\Files\HB_Bridge\` sendiri. Python Brain X membaca/menulis file di data folder terminal X (path absolut di `config.py` per terminal) |
| `HB3_CMD_STATE (5) "existing"` | Constant ada, fungsionalitas nol (dead code). Di spek ini STATE **diimplementasikan baru** (opsional; kanal utama = state.csv) |
| "Reuse 100% payload OPEN/CLOSE" | Packet **di-extend** jadi v4 160 byte (lihat §4) — field brain (lot_main/lot_over/magic/confidence/regime) tidak ada di v3 |
| `SRV_MAX_RETRIES 30` sebagai proteksi Python-down | Bukan proteksi. Proteksi Python-down = **heartbeat monitor baru** (§3) |

### 1.2 Topologi file per-terminal

Semua path relatif terhadap `MQL5\Files\` milik **terminal masing-masing**:

```
Terminal A (Broker Main)                      Terminal B (Broker Overlay)
MQL5\Files\HB_Bridge\tick_main.csv   ←Feeder  MQL5\Files\HB_Bridge\tick_over.csv   ←Feeder
MQL5\Files\HB_Bridge\hb.txt          ←Python  MQL5\Files\HB_Bridge\hb.txt          ←Python
MQL5\Files\HB_Bridge\state.csv       →Python  MQL5\Files\HB_Bridge\state.csv       →Python
pipe: \\.\pipe\MQL5_HB3_<key>_M_EXT  ←Python  pipe: \\.\pipe\MQL5_HB3_<key>_O_EXT  ←Python
        (EA A = server, Brain A = client)     (EA B = server, Brain B = client)
```

Redis (localhost:6379) hanya antar process Python (`hb:tick:main`, `hb:tick:over`, `hb:basis`, `hb:regime`, `hb:command`) — EA tidak tahu Redis ada.

### 1.3 Interaksi dengan mode existing

| Kombinasi | Status di v1.38 fase 1 | Alasan |
|---|---|---|
| EXT + DATA_LOCAL (1 terminal, 2 simbol) | ✅ didukung | EA eksekusi kedua kaki lokal (perilaku `OpenBasisPosition` LOCAL existing) |
| EXT + DATA_PIPE (2 terminal) | ✅ didukung, **pipe trade EA↔EA (HB3 v3) di-suppress** | Master TIDAK lagi mengirim `HB3_CMD_OPEN/CLOSE` ke slave; tiap EA eksekusi kaki miliknya sendiri (EA A: Main, EA B: Overlay) atas perintah Brain masing-masing. Pipe IND↔IND (tick sinkronisasi) tetap jalan normal → P1 z-stop tetap bisa dihitung di kedua terminal |
| EXT + ShadowMode | ❌ `INIT_PARAMETERS_INCORRECT` fase 1 | Paper trade dilakukan di backtest Python, bukan ditempel ke eksekutor live |
| EXT + Strategy Tester | ❌ `INIT_FAILED` (log jelas) | Tester tidak punya Python; sama seperti DATA_PIPE |
| `InpUseExternalBrain=false` | ✅ semua kombinasi lama | Regresi nol |

---

## 2. Input group "EXTERNAL BRAIN (v1.38)"

Ditambahkan SETELAH group "===== FILTER SINYAL (P5, v1.29) =====", SEBELUM "===== Take Profit =====" (menjaga posisi argumen iCustom: iCustom fallback berhenti di arg group-12 SHADOW PANEL, group baru berada setelahnya → **urutan iCustom tidak berubah**, aman).

```mql5
enum ENUM_BRAIN_EMERGENCY { EMERGENCY_CLOSE_ALL = 0, EMERGENCY_NO_NEW = 1 };

input group "===== EXTERNAL BRAIN (v1.38) ====="
// false = identik v1.37 (regresi 0). true = EA jadi eksekutor pasif.
input bool                InpUseExternalBrain     = false;
// "" = pakai InpSyncKey. Pipe EXT = \\.\pipe\MQL5_HB3_<key>_<M|O>_EXT
input string              InpBrainPipeKey         = "";
// File heartbeat (Python tulis, EA baca): "HBHBT|<uptime_ms>|<status>|<model_ver>"
input string              InpBrainHBFile          = "HB_Bridge/hb.txt";
// umur heartbeat maksimum (detik) sebelum NO-NEW-TRADES
input int                 InpBrainHBNoTradeSec    = 5;
// umur heartbeat (detik) sebelum EMERGENCY (harus > NoTradeSec)
input int                 InpBrainHBEmergencySec  = 30;
// aksi emergency saat brain mati
input ENUM_BRAIN_EMERGENCY InpBrainEmergencyMode  = EMERGENCY_CLOSE_ALL;
// Cross-validate perintah OPEN brain dengan gate EA (master switch)
input bool                InpBrainCrossValidate   = true;
input bool                InpBrainCrossMR         = true;    // gate P2a (MRSeparatorFilterOK)
input bool                InpBrainCrossAgg        = true;    // gate P4 (AggEntryAllowed)
input bool                InpBrainCrossLiquidity  = true;    // gate P5 (LiquidityFilterOK)
input bool                InpBrainCrossPriceMode  = true;    // gate arah (PriceModeAllowsEntry)
// STALE: aktifkan kembali FSM exit lokal (cross-MA + z-stop)
input bool                InpBrainFailoverExits   = true;
// hard cap lot perintah brain (0 = off; normalisasi broker tetap jalan)
input double              InpBrainMaxLotMain      = 0.0;
// interval tulis state.csv (detik, >=1)
input int                 InpBrainStateWriteSec   = 1;
// interval OnTimer pump pipe EXT (ms, >=50)
input int                 InpBrainPumpMs          = 200;
```

**Validasi OnInit** (baris baru, return `INIT_PARAMETERS_INCORRECT` bila melanggar):
- `EXT && MQL_TESTER` → `INIT_FAILED` ("EXTERNAL BRAIN butuh Python live, tidak di tester").
- `EXT && InpShadowMode` → `INIT_PARAMETERS_INCORRECT`.
- `InpBrainHBNoTradeSec >= 2`, `InpBrainHBEmergencySec > InpBrainHBNoTradeSec`, `InpBrainPumpMs >= 50`, `InpBrainStateWriteSec >= 1`.
- `EXT && DATA_PIPE && !g_isMaster` → SLAVE tetap valid (EA B eksekusi kaki Overlay lokal — dilihat §3.5).

**Global state baru**: `g_extSrvHandle, g_extConnected, g_extRetryCount, g_extLastSeq, g_extBrainSession, g_brainHBLastUptimeMs, g_brainMode (ENUM_BRAIN_MODE {BM_OFF, BM_FRESH, BM_STALE, BM_EMERGENCY}), g_extFreshStreakMs, g_extStateFile, g_extLastStateWriteMs, g_extHandle` (handle file state.csv).

---

## 3. Behavior matrix heartbeat (inti v1.38)

### 3.1 Matriks mode

| # | Kondisi | Mode | Entry baru | Posisi terbuka | Aksi otomatis EA |
|---|---|---|---|---|---|
| B0 | `InpUseExternalBrain=false` | `BM_OFF` | FSM lokal (identik v1.37) | FSM lokal penuh (cross-MA, z-stop, averaging) | — nol bridge — |
| B1 | EXT on, umur HB **< 5s** **dan** pipe EXT connected | `BM_FRESH` | **hanya** dari `HB3_CMD_OPEN` brain → cross-validate gate (§5) → eksekusi kaki lokal → ACK | brain `CLOSE`; **hard-stop P1 z-stop tetap aktif** (tiap closed bar); cross-MA exit & averaging **nonaktif** (otoritas brain) | pump pipe tiap tick + OnTimer; tulis `state.csv` tiap 1s; ACK tiap perintah |
| B1b | umur HB **< 5s** tapi pipe **putus** | `BM_STALE*` | tidak ada (brain hidup tapi jalur perintah putus) | failover exit lokal aktif (sama B2) | log warn throttled; reconnect pipe |
| B2 | 5s ≤ umur HB **< 30s** | `BM_STALE` | **tidak ada** (brain maupun lokal) | `InpBrainFailoverExits=true` → FSM exit lokal penuh (cross-MA + z-stop); `false` → hanya z-stop | log warn tiap 10s; state.csv `mode=1` |
| B3 | umur HB **≥ 30s** | `BM_EMERGENCY` | tidak ada | per `InpBrainEmergencyMode`: **CLOSE_ALL** = close semua kaki lokal (`CloseMagicPositions` Main + Overlay lokal; di DATA_PIPE hanya kaki milik terminal ini — peer EA menjalankan aturan yang sama untuk kaki-nya → total tetap tertutup); **NO_NEW** = hold | log kritis sekali; state.csv `mode=2`; idle sampai B1 pulih |

### 3.2 Aturan transisi & domain waktu

- **Umur HB dihitung dalam domain uptime mesin**: `GetTickCount64()` EA vs nilai uptime di file `hb.txt` (Python: `ctypes.windll.kernel32.GetTickCount64()`). Sama-sama system-uptime ms → **valid walau Python restart**, tahan clock-skew antar proses di PC yang sama.
- Degradasi B1→B2→B3 murni fungsi umur HB (cek di OnTimer `InpBrainPumpMs`). Penurunan mode B3→B2→B1 butuh **streak 10 detik berturut-turut** HB fresh (`g_extFreshStreakMs`) — anti flap saat jaringan/file buruk.
- **Brain restart** terdeteksi dari `SESSION` berubah di packet (uptime saat brain start) → EA reset `g_extLastSeq = 0`, **wajib** terima `PING` dulu sebelum `OPEN` berikutnya dihormati (anti eksekusi command basi).
- **Idempotensi**: `SEQ` brain monotonik naik; `SEQ ≤ g_extLastSeq` → ACK `DONE` (echo, tanpa eksekusi) — sama seperti pola `ProcessSlaveRxPacket` existing.
- Pemulihan dari EMERGENCY: mode kembali `BM_FRESH` hanya setelah streak fresh; EA **tidak** membuka posisi sendiri — menunggu `OPEN` brain. Log `✅ Brain restored | mode=FRESH`.

### 3.3 OnTick / OnTimer v1.38 (urutan)

```
OnTick:
  RefreshShadowMirror/PublishShadowGV   (tidak berubah; EXT memblok Shadow di init)
  if !InpEnableSignals return           (tidak berubah)
  TryReuseChartIndicator               (tidak berubah)
  if EXT: ExtPump()                     ← BARU: HousekeepingServerEXT + DrainEXT + proses packet
          ExtHeartbeatCheck()           ← BARU: transisi mode B1/B2/B3
          if !g_indiHandle return       (P1 butuh buffer IND)
          bar-gate closed bar (sama seperti existing)
          ReadClosedBar + sanity        (sama)
          update hedge ratio            (hanya relevan untuk log; lot ditentukan brain)
          CheckZStopFailSafe()          ← BARU: P1 z-stop TANPA cross-MA exit (B1) /
                                           full exit lokal (B2 bila FailoverExits)
          if BM_OFF → ProcessSignalFSM() (jalur lama utuh)
          return
  ... (jalur lama v1.37 utuh untuk BM_OFF, byte-per-byte)

OnTimer (EventSetMillisecondTimer(InpBrainPumpMs), SET saat EXT on — master v1.37 tadinya tanpa timer):
  ExtPump(); ExtHeartbeatCheck();
  ExtWriteStateCSV()  (throttle InpBrainStateWriteSec)
  (jalur lama slave PipePollSlave tetap jalan bila DATA_PIPE slave — IND sync tidak disentuh)
```

---

## 4. Protokol pipe EXT (packet v4, 160 byte)

### 4.1 Kenapa versi terpisah

`DrainClientPipe` v3 membuang diam-diam packet dengan `VERSION ≠ 3` — bump versi di pipe yang sama = upgrade serentak kedua sisi. Karena EXT pipe **hanya** dipakai Python↔EA (EA↔EA tetap v3 di pipe lama), EXT aman memakai **versi & ukuran sendiri** tanpa menyentuh traffic lama.

### 4.2 Layout HB3_EXT v4 (160 byte, little-endian, byte 0–87 identik v3)

| Offset | Field | Tipe | Keterangan |
|---|---|---|---|
| 0 | MAGIC | uint | `0x48423354` ("HB3T", sama v3) |
| 4 | VERSION | ushort | **4** (EXT pipe saja) |
| 6 | CMD | ushort | 0 OPEN, 1 CLOSE, 2 ACK, 3 SPEC(reserved), 4 PING, 5 STATE(reserved fase 1), **6 HEARTBEAT(reserved — heartbeat via file)**, 7 REGIME(reserved) |
| 8 | SEQ | uint | brain monotonik |
| 12 | ISSELL | uint | 1 = SELL basis |
| 16 | LOT_MAIN | double | lot kaki Main (brain, pra-normalisasi) |
| 24 | LOT_OVER | double | lot kaki Overlay (brain, pra-normalisasi) |
| 32 | RETCODE | uint | ACK: `TRADE_RETCODE_DONE / _DONE_PARTIAL / _ERROR` |
| 36 | STATE | uint | 0 FLAT, 1 POS_SELL, 2 POS_BUY (snapshot eksekutor) |
| 40–63 | TICKVAL/TICKSIZE/CONTSIZE | double ×3 | reserved (0) — masa depan: SPEC brain |
| 64 | SENTMS | ulong | uptime ms pengirim |
| 72 | SESSION | ulong | uptime ms saat brain/EA start (deteksi restart) |
| 80 | TXID | ulong | korrelasi id brain; ACK echo |
| **88** | **MAGIC52** | ulong | `g_magic` eksekutor (brain cross-check identitas) |
| **96** | **CONFIDENCE** | double | 0..1 (diagnostik/log) |
| **104** | **REGIME** | uint | 0 mean_revert, 1 trend_up, 2 trend_down, 3 volatile, 4 stable_flat |
| **108** | **BRAIN_STATUS** | uint | 0 OK, 1 DEGRADED, 2 STARTING, 3 SHUTDOWN, 4 PANIC |
| **112** | **MODEL_VER** | uint | versi model brain (monotonik) |
| **116** | **HB_TS_MS** | ulong | uptime saat brain compose packet |
| **124** | **EXEC_VER** | uint | versi eksekutor: EA v1.38 → `138` |
| **128** | **REASON** | uint | ACK reject: 0 none, 1 MR, 2 AGG, 3 LIQ, 4 PRICEMODE, 5 SEQ, 6 STATE, 7 LOT, 8 HB_STALE, 9 PIPE |
| 132 | RESERVED[28] | uchar×28 | nol |

### 4.3 Semantik perintah (EA sisi server)

| Cmd | Arah | Perilaku EA |
|---|---|---|
| `PING` (4) | brain→EA | Balas ACK `DONE`, `STATE`=snapshot, `EXEC_VER`, tanpa efek trading. **Wajib** sebelum OPEN pertama & setelah brain restart |
| `OPEN` (0) | brain→EA | urutan: (1) mode harus `BM_FRESH`; (2) `MAGIC52 == g_magic` else reject REASON=STATE; (3) `SEQ` baru; (4) pilih lot per role — `SIDE_MAIN`→`LOT_MAIN`, `SIDE_OVERLAY`→`LOT_OVER`, `NormalizeLot`, cap `InpBrainMaxLotMain`; (5) cross-validate gate §5; (6) guard state: OPEN arah sama hanya bila `InpAllowAveraging` (REJECT REASON=STATE bila tidak; OPEN arah berlawanan selalu reject — harus CLOSE dulu); (7) eksekusi **kaki lokal saja**: DATA_LOCAL → keduanya (Main+Overlay, rollback existing bila leg-2 gagal), DATA_PIPE → kaki milik terminal ini; (8) ACK `retcode` + `REASON`; (9) sukses → set `g_inSellPos/g_inBuyPos`, `SaveState()` |
| `CLOSE` (1) | brain→EA | DATA_LOCAL → close kedua kaki lokal; DATA_PIPE → kaki sendiri. Sukses → clear FSM pos, `SaveState()`, ACK `DONE`. `CaptureClosedPnL()` tetap dipanggil (P5 loss-aware tetap hidup) |
| `ACK` (2) | EA→brain | selalu `SEQ`+`TXID` echo + `RETCODE` + `REASON` + `STATE` |
| `STATE` (5) | EA→brain | fase 1: reserved (kanal utama state = `state.csv`). Disiapkan untuk fase 2 push-on-change |

Implementasi pipe = **duplikat** `CreateServerPipeCore/HousekeepingServer/WriteAll/DrainClientPipe` dengan prefiks `Ext*` dan konstanta sendiri (`EXT_PIPE_*`, `SRV_MAX_RETRIES_EXT=30` hanya cap retry create — bukan fail-safe). Duplikasi ~150 baris disengaja: **nol sentuhan** ke fungsi pipe produksi v3 (risiko regresi minimal); dedup/refactor menyusul.

---

## 5. Cross-validate gate (perintah OPEN brain)

Dipanggil berurutan; fail pertama menentukan `REASON`, ACK dikirim `RETCODE=TRADE_RETCODE_ERROR` + log satu baris:

```
1. InpBrainCrossMR         → MRSeparatorFilterOK()                → REASON=1 (MR)
2. InpBrainCrossAgg        → AggEntryAllowed(lotMain)             → REASON=2 (AGG)
3. InpBrainCrossLiquidity  → LiquidityFilterOK()                  → REASON=3 (LIQ)
4. InpBrainCrossPriceMode  → PriceModeAllowsEntry(isSellSide)     → REASON=4 (PRICEMODE)
5. lot: NormalizeLot > 0 && cap InpBrainMaxLotMain                → REASON=7 (LOT)
```

Semua default ON. Ini implementasi literal klaim proposal "`CrossValidate=true` jalankan P2a (block bila brain & P2a tak setuju)" — diperluas ke P4/P5/PriceMode karena ketiganya gate existing yang sudah production.

**P1 z-stop di mode FRESH**: diekstrak dari `ProcessSignalFSM` menjadi `CheckZStopFailSafe()` — exit paksa bila `z > th` (SELL) / `z < -th` (BUY), set `armedExpired`, cooldown, `SaveState()`. Log event `🛑 Z-STOP (EXT fail-safe)` — brain mendeteksi lewat state.csv (in_pos berubah) dan wajib reconcile (kontrak brain, bukan EA).

---

## 6. Kontrak file bridge

Semua ANSI, LF, tanpa escaping (tidak ada koma di field), **atomic write** di sisi penulis (tulis `.tmp` lalu rename/os.replace di Python; EA: tulis ulang file kecil tiap interval — aman karena EA satu penulis).

### 6.1 `HB_Bridge/hb.txt` — Python → EA (heartbeat, tiap 1s)

```
HBHBT|<uptime_ms>|<status 0..4>|<model_ver>
contoh:  HBHBT|128734021|0|17
```
EA hanya membaca baris pertama yang valid. File hilang/tak terbaca = umur HB dianggap ∞ (→B3 bila sebelumnya pernah FRESH; →BM_STALE bila belum pernah — EA baru hidup tanpa brain tidak langsung emergency-close posisi yang tak ada).

### 6.2 `HB_Bridge/state.csv` — EA → Python (tiap `InpBrainStateWriteSec`)

Header (sekali saat file 0 byte) + baris:
```
ts_ms,in_sell,in_buy,equity,pnl_open,cooldown_left,zscore_last,mode,magic,last_ack_seq
128734000,1,0,10500.25,-12.40,0,1.83,0,3400123456789,2041
```
- `mode`: 0 FRESH / 1 STALE / 2 EMERGENCY (memperluas proposal: brain butuh tahu mode EA, bukan cuma posisi)
- `zscore_last`: diagnostik; `pnl_open`: P/L mengambang kaki lokal (MTM sederhana)
- Brain monitor: baris stale > 5s → EA mati/berhenti → brain berhenti kirim OPEN (kontrak sisi brain, bukan EA)

### 6.3 `HB_Bridge/tick.csv` — DataFeeder_EA → Python (append per tick)

```
time_msc,bid,ask,vol
1731997123456,82.145,82.155,1.0
```
- `time_msc` = `MqlTick.time_msc` (waktu broker); `bid/ask` dgn `_Digits`; `vol` = `volume_real` (double; banyak broker FX = 0 → Python perlakukan opsional)
- Append-only; rotasi §7; Python tail offset-resume (poin proposal Fase 1 `tick_collector.py` sudah ada)

---

## 7. DataFeeder_EA.mq5 (EA baru, ~120–150 baris)

### 7.1 Penempatan

**Satu EA per chart** — MT5 tidak mengizinkan 2 EA di chart yang sama, jadi DataFeeder dipasang di **chart terpisah** dengan simbol yang sama (TF apa pun; ia hanya hidup di `OnTick`). Alternatif yang dicatat sebagai opsi B: integrasi feeder ke dalam EA v1.38 lewat input `InpBrainTickFile` (menghemat chart, timing tick sinkron dgn FSM) — fase 1 tetap pilihan A (proposal-faithful, decoupled).

### 7.2 Input

```mql5
input group "===== DATA FEEDER ====="
input string InpOutFile      = "HB_Bridge/tick.csv"; // relatif MQL5\Files\
input bool   InpWriteHeader  = true;                  // tulis header bila file kosong
input bool   InpOnlyChanged  = false;                 // true = skip tick harga sama
input double InpRotateMB     = 64;                    // 0 = tanpa rotasi
input int    InpFlushEvery   = 1;                     // flush tiap N tick (1 = paling segar)
```

### 7.3 Perilaku (pseudo-code)

```
OnInit:
  FolderCreate("HB_Bridge")                        // idempotent
  buka file: FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_SHARE_READ|FILE_SHARE_WRITE
  FileSeek(END); bila FileTell()==0 && InpWriteHeader → "time_msc,bid,ask,vol\n"
  (file TIDAK ditutup selama EA hidup — handle keep-open, tanpa open/close per tick)

OnTick:
  SymbolInfoTick(_Symbol, t) → gagal: return
  bila InpOnlyChanged && bid/ask == sebelumnya → return
  line = time_msc + "," + DoubleToString(bid,_Digits) + "," + DoubleToString(ask,_Digits)
         + "," + DoubleToString(t.volume_real, 2) + "\n"
  n = FileWriteString(h, line)
  bila n != StringLen(line)  → tutup & buka ulang + log throttle 10s (file dipindah/dihapus manual)
  bila ++counter % InpFlushEvery == 0 → FileFlush(h)
  bila InpRotateMB > 0 && FileSize(h) > limit → tutup; FileMove(InpOutFile, 0,
       InpOutFile + "." + TimeToString(TimeCurrent(), TIME_DATE) + "_<hhmm>.csv", FILE_REWRITE);
       buka ulang + header

OnDeinit:
  FileFlush + FileClose
```

### 7.4 Catatan

- Di Strategy Tester file ditulis ke sandbox tester → berguna untuk **generate training corpus** tanpa live (post-process gabung per hari).
- Biaya per tick ≈ puluhan µs (append kecil + flush). 100 tick/dtk pun < 1% CPU.
- Nama file dibedakan per chart: `tick_main.csv` (chart Main) / `tick_over.csv` (chart Overlay) lewat `InpOutFile`.

---

## 8. Edge cases yang WAJIB diuji

1. **Restart EA mid-position**: `ReconcilePositions` rebuild dari broker (existing), `state.csv` langsung menuliskan posisi → brain reconcile dari file, bukan dari asumsi.
2. **Restart Python mid-position**: `SESSION` berubah → EA reset seq, minta PING; posisi tetap dikelola (z-stop tetap hidup; bila brain tak kembali → B2 failover exits → B3 emergency).
3. **Market tutup / weekend**: brain berhenti kirim HB saat market closed (kontrak brain) → EA masuk B2/B3 — tanpa posisi terbuka ini tanpa efek; dengan posisi → emergency close JELAS terjadi dan dianggap perilaku benar (posisi tidak boleh lewat weekend tanpa pengawas).
4. **OPEN saat brain fresh tapi IND belum warmup** (`MRSeparatorFilterOK` return false karena `barsElapsed < MinBars`) → reject REASON=1 sampai warmup selesai.
5. **DATA_PIPE + EXT**: master suppress `PipeSendCommand` (log sekali `EXT mode: pipe trade EA↔EA di-nonaktifkan`); slave OnTick tidak lagi early-return (butuh jalur `CheckZStopFailSafe` + ExtPump sendiri).
6. **Pipe collision** dua pair di mesin sama → SyncKey unik per pair (konvensi existing) + suffix role EXT.
7. **File hb.txt dihapus manual** → umur = ∞ → B3 (perilaku disengaja: lebih aman emergency daripada trade tanpa pengawas).

## 9. Regression test checklist (urut eksekusi)

| # | Test | Kriteria lulus |
|---|---|---|
| R1 | `InpUseExternalBrain=false`, backtest setting v1.37 | equity curve **identik 100%** (bitwise report tester) |
| R2 | EXT on, tanpa Python (hb.txt tak ada, posisi flat) | init OK, mode STALE, nol trade, log throttled — tidak crash |
| R3 | EXT on, Python mock kirim OPEN (pywin32, packet v4) | ACK DONE dalam <100ms, posisi terbuka, state.csv benar |
| R4 | R3 + `InpBrainCrossMR=false` kondisi non-stationer | ACK ERROR REASON=1 |
| R5 | Matikan Python dengan posisi terbuka | 5s → STALE (failover exit); 30s → EMERGENCY close; log kritis; resume setelah Python balik |
| R6 | Open brain arah sama 2× (tanpa averaging) | kedua kalinya REJECT REASON=6 |
| R7 | Seq replay (kirim SEQ lama) | ACK DONE tanpa eksekusi |
| R8 | DATA_PIPE 2 terminal + EXT, matikan Brain B | EA B emergency close kaki Overlay; EA A tetap FRESH (HB terpisah) |
| R9 | DataFeeder 24 jam + tick_collector.py | parquet harian row-count == CSV (minus rotasi), nol duplikat offset |
| R10 | Tester + DataFeeder | file training terbentuk di sandbox tester |

## 10. Urutan implementasi & estimasi

| Tahap | Isi | Estimasi |
|---|---|---|
| I-1 | `DataFeeder_EA.mq5` (mandiri, nol risiko) | 120–150 baris |
| I-2 | v1.38: input group + validasi + global state + guard mode | ~120 baris |
| I-3 | v1.38: pipe EXT (duplikat Ext*) + parser packet v4 + ACK | ~250 baris |
| I-4 | v1.38: heartbeat monitor + behavior matrix + CheckZStopFailSafe refactor | ~150 baris |
| I-5 | v1.38: cross-validate gate + dispatcher OPEN/CLOSE + state.csv | ~180 baris |
| I-6 | `mock_brain.py` (pywin32 client: PING/OPEN/CLOSE/HB writer untuk R3–R8) | ~150 baris Python |

Total kode MQL5 baru ≈ **700 baris** (konsisten dgn estimasi proposal §3.4 "500–800"). Setelah implementasi: panduan doc dapat section baru "§10-bis Mode EXTERNAL BRAIN" + changelog v1.38.

## 11. Keputusan default yang bisa digeser (tidak memblokir implementasi)

| Keputusan | Default spek ini | Alternatif |
|---|---|---|
| Exit saat brain fresh | cross-MA exit NONAKTIF (brain otoritas penuh; P1 tetap hidup) | cross-MA exit tetap lokal (risiko double-decision dgn brain) |
| STALE | failover exit lokal penuh (`InpBrainFailoverExits=true`) | hanya z-stop (posisi bisa menggantung lama) |
| EMERGENCY | close semua kaki lokal | NO_NEW saja (`InpBrainEmergencyMode`) |
| HB via file vs packet 6 | **file** (survive pipe putus) | packet HEARTBEAT (fase 2 bila perlu) |
| DataFeeder | EA terpisah di chart sendiri | integrasi ke EA v1.38 (opsi B, §7.1) |

---

**Referensi silang**: panduan `Kode_Penjelasan_dan_Panduan_HybridBasis.md` (v1.37) · proposal porting Python (Bagian 3, §3.4) · koreksi terverifikasi 2026-11-19 (packet 104B/offset, SRV_MAX_RETRIES, Anis-Lloyd v1.37, HB3_CMD_STATE dead, shadow state v2).

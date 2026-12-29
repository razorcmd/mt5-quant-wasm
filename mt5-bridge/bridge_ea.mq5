//+------------------------------------------------------------------+
//|                                                    bridge_ea.mq5 |
//|                        MT5 Quant Bridge (Kalman 1D + Z-Score)    |
//+------------------------------------------------------------------+
#property copyright "Arif Bijaksana - MT5 Quant Wasm"
#property version   "1.00"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- Parameter Model Matematika
input double InpProcessNoise      = 0.01;   // Kalman Q (Process Noise)
input double InpMeasurementNoise  = 1.00;   // Kalman R (Measurement Noise)
input int    InpZScorePeriod      = 50;     // Window hitung Mean & StdDev Z-Score
input double InpZEntryThreshold   = 2.2;    // Batas |Z-Score| untuk entry
input int    InpATRPeriod         = 14;     // Period ATR untuk Stop Loss dinamis
input double InpSLMultiplier      = 1.5;    // Stop Loss = ATR * Multiplier
input double InpTPMultiplier      = 2.5;    // Take Profit = ATR * Multiplier

//--- Parameter Risiko (Fractional Kelly / Max Risk Cap)
input double InpWinProbEst        = 0.50;   // Estimasi probabilitas menang (hasil backtest)
input double InpKellyFraction     = 0.25;   // Quarter-Kelly (0.25)
input double InpMaxRiskPercent    = 1.0;    // Batas maksimal risiko per trade (%)
input ulong  InpMagicNumber       = 20261228;
input int    InpSlippage          = 30;     // Max deviasi slippage (points)

//--- State Internal Kalman 1D
double   g_kalman_est   = 0.0;
double   g_kalman_cov   = 1.0;
bool     g_initialized  = false;
datetime g_last_bar     = 0;
int      g_atr_handle   = INVALID_HANDLE;

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippage);

   g_atr_handle = iATR(_Symbol, _Period, InpATRPeriod);
   if(g_atr_handle == INVALID_HANDLE)
   {
      Print("Gagal membuat handle ATR.");
      return(INIT_FAILED);
   }

   double close_arr[];
   if(CopyClose(_Symbol, _Period, 1, 1, close_arr) == 1)
   {
      g_kalman_est  = close_arr[0];
      g_kalman_cov  = 1.0;
      g_initialized = true;
   }

   Print("MT5 Quant Bridge EA aktif pada ", _Symbol, " | Pastikan dijalankan di akun DEMO terlebih dahulu.");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_atr_handle != INVALID_HANDLE)
      IndicatorRelease(g_atr_handle);
}

//+------------------------------------------------------------------+
//| Update 1D Kalman Filter (identik dengan engine-wasm/src/lib.rs)  |
//+------------------------------------------------------------------+
double KalmanUpdate(double measurement)
{
   if(!g_initialized)
   {
      g_kalman_est  = measurement;
      g_kalman_cov  = 1.0;
      g_initialized = true;
      return g_kalman_est;
   }
   double pred_cov = g_kalman_cov + InpProcessNoise;
   double denom    = pred_cov + InpMeasurementNoise;
   if(denom <= 0.0) return g_kalman_est;

   double gain = pred_cov / denom;
   g_kalman_est = g_kalman_est + gain * (measurement - g_kalman_est);
   g_kalman_cov = (1.0 - gain) * pred_cov;
   return g_kalman_est;
}

//+------------------------------------------------------------------+
//| Hitung Z-Score harga penutupan terhadap window historis          |
//+------------------------------------------------------------------+
bool CalcZScore(double current_price, double &out_zscore)
{
   double closes[];
   int copied = CopyClose(_Symbol, _Period, 1, InpZScorePeriod, closes);
   if(copied < InpZScorePeriod) return false;

   double sum = 0.0;
   for(int i = 0; i < copied; i++) sum += closes[i];
   double mean = sum / copied;

   double sq_diff = 0.0;
   for(int i = 0; i < copied; i++)
      sq_diff += MathPow(closes[i] - mean, 2);

   double std_dev = MathSqrt(sq_diff / copied);
   if(std_dev <= 0.0) return false;

   out_zscore = (current_price - mean) / std_dev;
   return true;
}

//+------------------------------------------------------------------+
//| Hitung ukuran lot berdasarkan Fractional Kelly + Max Risk Cap    |
//+------------------------------------------------------------------+
double CalcLotSize(double sl_distance_price)
{
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double payoff_ratio = InpTPMultiplier / InpSLMultiplier;
   double raw_edge = InpWinProbEst - (1.0 - InpWinProbEst) / payoff_ratio;
   double kelly_pct = MathMax(0.0, raw_edge) * InpKellyFraction * 100.0;

   // Batasi risiko agar tidak pernah melebihi InpMaxRiskPercent
   double risk_pct = MathMin(kelly_pct, InpMaxRiskPercent);
   if(risk_pct <= 0.0) return 0.0;

   double risk_money = balance * (risk_pct / 100.0);
   double tick_size  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tick_value = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(tick_size <= 0.0 || tick_value <= 0.0 || sl_distance_price <= 0.0) return 0.0;

   double sl_ticks = sl_distance_price / tick_size;
   double lot_raw  = risk_money / (sl_ticks * tick_value);

   double min_lot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double max_lot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double lot_step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   double lots = MathFloor(lot_raw / lot_step) * lot_step;
   if(lots < min_lot) lots = min_lot;
   if(lots > max_lot) lots = max_lot;
   return lots;
}

//+------------------------------------------------------------------+
//| Cek apakah sudah ada posisi terbuka oleh EA ini                  |
//+------------------------------------------------------------------+
bool HasOpenPosition()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(PositionSelectByTicket(ticket))
      {
         if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
            PositionGetInteger(POSITION_MAGIC) == (long)InpMagicNumber)
            return true;
      }
   }
   return false;
}

//+------------------------------------------------------------------+
//| Expert tick function (eksekusi hanya saat candle baru terbentuk) |
//+------------------------------------------------------------------+
void OnTick()
{
   datetime current_bar = iTime(_Symbol, _Period, 0);
   if(current_bar == g_last_bar) return; // Proses 1x per bar baru
   g_last_bar = current_bar;

   double close_arr[];
   if(CopyClose(_Symbol, _Period, 1, 1, close_arr) != 1) return;
   double last_close = close_arr[0];

   // Update Kalman Filter 1D
   double kalman_val = KalmanUpdate(last_close);

   // Jika sudah ada posisi terbuka, tunggu sampai kena SL/TP
   if(HasOpenPosition()) return;

   // Hitung Z-Score & ATR
   double z = 0.0;
   if(!CalcZScore(last_close, z)) return;

   double atr_arr[];
   if(CopyBuffer(g_atr_handle, 0, 1, 1, atr_arr) != 1) return;
   double atr = atr_arr[0];
   if(atr <= 0.0) return;

   double sl_dist = atr * InpSLMultiplier;
   double tp_dist = atr * InpTPMultiplier;
   double lots    = CalcLotSize(sl_dist);
   if(lots <= 0.0) return;

   int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   // Sinyal Mean Reversion:
   // Harga jauh di bawah mean (Z < -Threshold) & mulai naik mendekati Kalman -> BUY
   if(z <= -InpZEntryThreshold && last_close < kalman_val)
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl  = NormalizeDouble(ask - sl_dist, digits);
      double tp  = NormalizeDouble(ask + tp_dist, digits);
      trade.Buy(lots, _Symbol, ask, sl, tp, "QuantWasm BUY Z=" + DoubleToString(z, 2));
   }
   // Harga jauh di atas mean (Z > +Threshold) & mulai turun dari Kalman -> SELL
   else if(z >= InpZEntryThreshold && last_close > kalman_val)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl  = NormalizeDouble(bid + sl_dist, digits);
      double tp  = NormalizeDouble(bid - tp_dist, digits);
      trade.Sell(lots, _Symbol, bid, sl, tp, "QuantWasm SELL Z=" + DoubleToString(z, 2));
   }
}
//+------------------------------------------------------------------+
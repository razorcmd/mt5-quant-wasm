//+------------------------------------------------------------------+
//|                                                    bridge_ea.mq5 |
//|             MT5 Quant Bridge v1.1 (Kalman Slope + Z-Score)       |
//+------------------------------------------------------------------+
#property copyright "Arif Bijaksana - MT5 Quant Wasm"
#property version   "1.10"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- Parameter Model Matematika
input double InpProcessNoise      = 0.01;   // Kalman Q (Process Noise)
input double InpMeasurementNoise  = 1.00;   // Kalman R (Measurement Noise)
input int    InpZScorePeriod      = 50;     // Window hitung Mean & StdDev Z-Score
input double InpZEntryThreshold   = 1.8;    // Batas |Z-Score| untuk entry
input int    InpATRPeriod         = 14;     // Period ATR untuk Stop Loss dinamis
input double InpSLMultiplier      = 2.0;    // Stop Loss = ATR * Multiplier
input double InpTPMultiplier      = 3.0;    // Take Profit = ATR * Multiplier

//--- Parameter Risiko (Fractional Kelly / Max Risk Cap)
input double InpWinProbEst        = 0.50;   // Estimasi probabilitas menang
input double InpKellyFraction     = 0.25;   // Quarter-Kelly (0.25)
input double InpMaxRiskPercent    = 1.0;    // Batas maksimal risiko per trade (%)
input bool   InpAllowMinLotBypass = false;  // FALSE = batal entry jika lot < min_lot
input ulong  InpMagicNumber       = 20261229;
input int    InpSlippage          = 30;     // Max deviasi slippage (points)

//--- State Internal Kalman 1D
double   g_kalman_est   = 0.0;
double   g_kalman_prev  = 0.0;
double   g_kalman_cov   = 1.0;
bool     g_initialized  = false;
datetime g_last_bar     = 0;
int      g_atr_handle   = INVALID_HANDLE;

int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippage);

   g_atr_handle = iATR(_Symbol, _Period, InpATRPeriod);
   if(g_atr_handle == INVALID_HANDLE) return(INIT_FAILED);

   double close_arr[];
   if(CopyClose(_Symbol, _Period, 1, 1, close_arr) == 1)
   {
      g_kalman_est  = close_arr[0];
      g_kalman_prev = close_arr[0];
      g_kalman_cov  = 1.0;
      g_initialized = true;
   }
   return(INIT_SUCCEEDED);
}

void OnDeinit(const int reason)
{
   if(g_atr_handle != INVALID_HANDLE) IndicatorRelease(g_atr_handle);
}

double KalmanUpdate(double measurement)
{
   g_kalman_prev = g_kalman_est;
   if(!g_initialized)
   {
      g_kalman_est  = measurement;
      g_kalman_prev = measurement;
      g_kalman_cov  = 1.0;
      g_initialized = true;
      return g_kalman_est;
   }
   double pred_cov = g_kalman_cov + InpProcessNoise;
   double denom    = pred_cov + InpMeasurementNoise;
   if(denom <= 0.0) return g_kalman_est;

   double gain  = pred_cov / denom;
   g_kalman_est = g_kalman_est + gain * (measurement - g_kalman_est);
   g_kalman_cov = (1.0 - gain) * pred_cov;
   return g_kalman_est;
}

bool CalcZScore(double current_price, double &out_zscore)
{
   double closes[];
   int copied = CopyClose(_Symbol, _Period, 1, InpZScorePeriod, closes);
   if(copied < InpZScorePeriod) return false;

   double sum = 0.0;
   for(int i = 0; i < copied; i++) sum += closes[i];
   double mean = sum / copied;

   double sq_diff = 0.0;
   for(int i = 0; i < copied; i++) sq_diff += MathPow(closes[i] - mean, 2);

   double std_dev = MathSqrt(sq_diff / copied);
   if(std_dev <= 0.0) return false;

   out_zscore = (current_price - mean) / std_dev;
   return true;
}

double CalcLotSize(double sl_distance_price)
{
   double balance      = AccountInfoDouble(ACCOUNT_BALANCE);
   double payoff_ratio = InpTPMultiplier / InpSLMultiplier;
   double raw_edge     = InpWinProbEst - (1.0 - InpWinProbEst) / payoff_ratio;
   double kelly_pct    = MathMax(0.0, raw_edge) * InpKellyFraction * 100.0;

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

   // Pengaman Modal Kecil: batalkan jika risiko 1% belum mencukupi min_lot
   if(lot_raw < min_lot)
   {
      if(!InpAllowMinLotBypass) return 0.0;
      return min_lot;
   }

   double lots = MathFloor(lot_raw / lot_step) * lot_step;
   if(lots > max_lot) lots = max_lot;
   return lots;
}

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

void OnTick()
{
   datetime current_bar = iTime(_Symbol, _Period, 0);
   if(current_bar == g_last_bar) return;
   g_last_bar = current_bar;

   double close_arr[];
   if(CopyClose(_Symbol, _Period, 1, 1, close_arr) != 1) return;
   double last_close = close_arr[0];

   double kalman_val   = KalmanUpdate(last_close);
   double kalman_slope = kalman_val - g_kalman_prev;

   if(HasOpenPosition()) return;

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

   // Follow-trend + Pullback Filter:
   // BUY hanya jika slope Kalman NAIK (> 0) & harga pullback (Z <= -Threshold atau dekat mean)
   if(kalman_slope > 0.0 && z <= -InpZEntryThreshold)
   {
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sl  = NormalizeDouble(ask - sl_dist, digits);
      double tp  = NormalizeDouble(ask + tp_dist, digits);
      trade.Buy(lots, _Symbol, ask, sl, tp, "QuantWasm v1.1 BUY Z=" + DoubleToString(z, 2));
   }
   // SELL hanya jika slope Kalman TURUN (< 0) & harga overextended di atas (Z >= +Threshold)
   else if(kalman_slope < 0.0 && z >= InpZEntryThreshold)
   {
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl  = NormalizeDouble(bid + sl_dist, digits);
      double tp  = NormalizeDouble(bid - tp_dist, digits);
      trade.Sell(lots, _Symbol, bid, sl, tp, "QuantWasm v1.1 SELL Z=" + DoubleToString(z, 2));
   }
}
//+------------------------------------------------------------------+
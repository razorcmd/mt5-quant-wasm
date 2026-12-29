//+------------------------------------------------------------------+
//|                                                    bridge_ea.mq5 |
//|        MT5 Quant Bridge v2.2 (KEC + BE Pyramid + Whitelist)      |
//+------------------------------------------------------------------+
#property copyright "Arif Bijaksana - MT5 Quant Wasm"
#property version   "2.20"
#property strict

#include <Trade\Trade.mqh>
CTrade trade;

//--- Parameter Model Matematika
input double InpProcessNoise      = 0.01;          // Kalman Q (Process Noise)
input double InpMeasurementNoise  = 1.00;          // Kalman R (Measurement Noise)
input int    InpZScorePeriod      = 50;            // Window hitung Mean & StdDev Z-Score
input int    InpATRPeriod         = 14;            // Period ATR untuk Stop Loss dinamis
input double InpSLMultiplier      = 2.0;           // Stop Loss = ATR * Multiplier
input double InpTPMultiplier      = 3.0;           // Take Profit = ATR * Multiplier

//--- Parameter KEC (Kalman-Efficiency Composite)
input int    InpERPeriod          = 20;            // Period Efficiency Ratio (ER)
input double InpMinER             = 0.20;          // Minimal ER (di bawah ini = sideways, skip)
input double InpKECThreshold      = 0.02;          // Ambang skor komposit KEC untuk entry
input double InpZMax              = 2.50;          // Batas Z-Score maksimal (cegah kejar pucuk)

//--- Break-Even Otomatis
input bool   InpUseBreakEven      = true;          // Aktifkan Break-Even otomatis
input double InpBETriggerATR      = 1.5;           // Geser SL saat profit >= ATR * nilai ini
input double InpBEOffsetATR       = 0.1;           // Buffer profit tipis di atas/bawah entry

//--- Fitur Baru v2.2: Pyramiding (Break-Even Scale-In)
input bool   InpUsePyramiding     = true;          // Tambah layer hanya saat posisi lama sudah BE
input int    InpMaxPyramidOrders  = 3;             // Maks total posisi terbuka bersamaan
input double InpPyramidRiskFactor = 0.75;          // Pengali risiko per layer berikutnya
input double InpPyramidStepATR    = 1.0;           // Jarak minimal dari entry terakhir (x ATR)

//--- Fitur Baru v2.2: Whitelist Jam Trading (Waktu Server MT5)
input bool   InpUseHourWhitelist  = true;          // Aktifkan whitelist jam terbaik saja
input string InpAllowedHours      = "0,5,6,22,23"; // Jam yang diizinkan (pisahkan koma)

//--- Parameter Risiko (Fractional Kelly / Max Risk Cap)
input double InpWinProbEst        = 0.50;          // Estimasi probabilitas menang
input double InpKellyFraction     = 0.25;          // Quarter-Kelly (0.25)
input double InpMaxRiskPercent    = 1.0;           // Batas maksimal risiko layer 1 (%)
input bool   InpAllowMinLotBypass = false;         // FALSE = batal entry jika lot < min_lot
input ulong  InpMagicNumber       = 20261229;
input int    InpSlippage          = 30;            // Max deviasi slippage (points)

//--- State Internal
double   g_kalman_est       = 0.0;
double   g_kalman_prev      = 0.0;
double   g_kalman_cov       = 1.0;
bool     g_initialized      = false;
datetime g_last_bar         = 0;
int      g_atr_handle       = INVALID_HANDLE;
bool     g_hour_allowed[24];

void ParseAllowedHours()
{
   ArrayInitialize(g_hour_allowed, false);
   if(!InpUseHourWhitelist)
   {
      ArrayInitialize(g_hour_allowed, true);
      return;
   }

   string parts[];
   int count = StringSplit(InpAllowedHours, ',', parts);
   for(int i = 0; i < count; i++)
   {
      string trimmed = parts[i];
      StringTrimLeft(trimmed);
      StringTrimRight(trimmed);
      if(StringLen(trimmed) == 0) continue;

      ushort first_char = StringGetCharacter(trimmed, 0);
      if(first_char < '0' || first_char > '9') continue;

      int h = (int)StringToInteger(trimmed);
      if(h >= 0 && h <= 23) g_hour_allowed[h] = true;
   }
}

int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpSlippage);
   ParseAllowedHours();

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

double CalcEfficiencyRatio(int period)
{
   double closes[];
   int copied = CopyClose(_Symbol, _Period, 1, period + 1, closes);
   if(copied < period + 1) return 0.0;

   double net_change = MathAbs(closes[period] - closes[0]);
   double volatility = 0.0;
   for(int i = 1; i <= period; i++)
      volatility += MathAbs(closes[i] - closes[i - 1]);

   if(volatility <= 0.0) return 0.0;
   return net_change / volatility;
}

bool IsAllowedTradingHour()
{
   if(!InpUseHourWhitelist) return true;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.hour < 0 || dt.hour > 23) return false;
   return g_hour_allowed[dt.hour];
}

void ManageBreakEven(double atr)
{
   if(!InpUseBreakEven || atr <= 0.0) return;
   int    digits   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double min_stop = (double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double trigger  = atr * InpBETriggerATR;
   double offset   = atr * InpBEOffsetATR;
   double bid      = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask      = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagicNumber) continue;

      long   type       = PositionGetInteger(POSITION_TYPE);
      double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
      double current_sl = PositionGetDouble(POSITION_SL);
      double current_tp = PositionGetDouble(POSITION_TP);

      if(type == POSITION_TYPE_BUY)
      {
         if(bid - open_price >= trigger)
         {
            double new_sl = NormalizeDouble(open_price + offset, digits);
            if(new_sl > current_sl + _Point && bid - new_sl > min_stop && (current_tp == 0.0 || new_sl < current_tp))
               trade.PositionModify(ticket, new_sl, current_tp);
         }
      }
      else if(type == POSITION_TYPE_SELL)
      {
         if(open_price - ask >= trigger)
         {
            double new_sl = NormalizeDouble(open_price - offset, digits);
            if((current_sl == 0.0 || new_sl < current_sl - _Point) && new_sl - ask > min_stop && (current_tp == 0.0 || new_sl > current_tp))
               trade.PositionModify(ticket, new_sl, current_tp);
         }
      }
   }
}

bool GetPyramidState(int &out_count, int &out_dir, double &out_anchor_price)
{
   out_count        = 0;
   out_dir          = 0;   // 0 = kosong, 1 = BUY, -1 = SELL
   out_anchor_price = 0.0;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)InpMagicNumber) continue;

      long   type       = PositionGetInteger(POSITION_TYPE);
      double open_price = PositionGetDouble(POSITION_PRICE_OPEN);
      double current_sl = PositionGetDouble(POSITION_SL);

      int pos_dir = 0;
      if(type == POSITION_TYPE_BUY)
      {
         pos_dir = 1;
         if(current_sl < open_price - (_Point * 0.5)) return false;
         if(out_count == 0 || open_price > out_anchor_price)
            out_anchor_price = open_price;
      }
      else if(type == POSITION_TYPE_SELL)
      {
         pos_dir = -1;
         if(current_sl <= 0.0 || current_sl > open_price + (_Point * 0.5)) return false;
         if(out_count == 0 || open_price < out_anchor_price)
            out_anchor_price = open_price;
      }
      else
      {
         return false;
      }

      if(out_dir == 0) out_dir = pos_dir;
      else if(out_dir != pos_dir) return false;

      out_count++;
   }

   if(out_count == 0) return true;
   if(!InpUsePyramiding) return false;
   if(out_count >= InpMaxPyramidOrders) return false;
   return true;
}

double CalcLotSize(double sl_distance_price, double risk_scale = 1.0)
{
   double balance      = AccountInfoDouble(ACCOUNT_BALANCE);
   double payoff_ratio = InpTPMultiplier / InpSLMultiplier;
   double raw_edge     = InpWinProbEst - (1.0 - InpWinProbEst) / payoff_ratio;
   double kelly_pct    = MathMax(0.0, raw_edge) * InpKellyFraction * 100.0;

   double risk_pct = MathMin(kelly_pct, InpMaxRiskPercent) * risk_scale;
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
   if(lot_step <= 0.0) return 0.0;

   if(lot_raw < min_lot)
   {
      if(!InpAllowMinLotBypass) return 0.0;
      return min_lot;
   }

   double lots = MathFloor(lot_raw / lot_step) * lot_step;
   if(lots > max_lot) lots = max_lot;

   int lot_digits = (lot_step >= 1.0) ? 0 : (int)MathRound(-MathLog10(lot_step));
   if(lot_digits < 0) lot_digits = 0;
   return NormalizeDouble(lots, lot_digits);
}

void OnTick()
{
   double atr_live[];
   if(CopyBuffer(g_atr_handle, 0, 1, 1, atr_live) == 1 && atr_live[0] > 0.0)
      ManageBreakEven(atr_live[0]);

   datetime current_bar = iTime(_Symbol, _Period, 0);
   if(current_bar == g_last_bar) return;
   g_last_bar = current_bar;

   double close_arr[];
   if(CopyClose(_Symbol, _Period, 1, 1, close_arr) != 1) return;
   double last_close = close_arr[0];

   double kalman_val   = KalmanUpdate(last_close);
   double kalman_slope = kalman_val - g_kalman_prev;

   int    pos_count    = 0;
   int    pos_dir      = 0;
   double anchor_price = 0.0;
   if(!GetPyramidState(pos_count, pos_dir, anchor_price)) return;
   if(!IsAllowedTradingHour()) return;

   double z = 0.0;
   if(!CalcZScore(last_close, z)) return;

   double atr = (ArraySize(atr_live) == 1) ? atr_live[0] : 0.0;
   if(atr <= 0.0) return;

   double sl_dist    = atr * InpSLMultiplier;
   double tp_dist    = atr * InpTPMultiplier;
   double risk_scale = (pos_count == 0) ? 1.0 : MathPow(InpPyramidRiskFactor, pos_count);
   double lots       = CalcLotSize(sl_dist, risk_scale);
   if(lots <= 0.0) return;

   double er = CalcEfficiencyRatio(InpERPeriod);
   if(er < InpMinER) return;

   double velocity  = kalman_slope / atr;
   double z_clamped = MathMin(MathAbs(z), InpZMax);
   double kec_score = er * velocity * (1.0 - (z_clamped / InpZMax));

   int    digits   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double ask      = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid      = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double min_step = atr * InpPyramidStepATR;
   string tag      = "KEC v2.2 L" + IntegerToString(pos_count + 1);

   bool allow_buy  = (pos_dir == 0) || (pos_dir == 1 && (ask - anchor_price >= min_step));
   bool allow_sell = (pos_dir == 0) || (pos_dir == -1 && (anchor_price - bid >= min_step));

   if(allow_buy && kec_score >= InpKECThreshold && last_close > kalman_val)
   {
      double sl = NormalizeDouble(ask - sl_dist, digits);
      double tp = NormalizeDouble(ask + tp_dist, digits);
      trade.Buy(lots, _Symbol, ask, sl, tp, tag + " BUY=" + DoubleToString(kec_score, 2));
   }
   else if(allow_sell && kec_score <= -InpKECThreshold && last_close < kalman_val)
   {
      double sl = NormalizeDouble(bid + sl_dist, digits);
      double tp = NormalizeDouble(bid - tp_dist, digits);
      trade.Sell(lots, _Symbol, bid, sl, tp, tag + " SELL=" + DoubleToString(kec_score, 2));
   }
}
//+------------------------------------------------------------------+
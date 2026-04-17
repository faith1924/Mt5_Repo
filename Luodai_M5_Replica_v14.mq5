#property strict
#property version   "14.00"
#property description "Luodai Replica v14 - low-frequency template from original logs"

#include <Trade/Trade.mqh>
CTrade trade;

input string           InpTradeSymbol              = "";
input ENUM_TIMEFRAMES  InpSignalTF                 = PERIOD_M5;
input double           InpLots                     = 0.01;

input int              InpStopLossPoints           = 25000;
input int              InpTakeProfitPoints         = 5000;

input bool             InpUseTimeFilter            = false;
input int              InpStartHourGMT8            = 10;
input int              InpEndHourGMT8              = 24;

input int              InpEMAPeriod                = 20;
input int              InpRSIPeriod                = 14;
input int              InpATRPeriod                = 14;

input double           InpImpulseATRMult           = 1.35;
input double           InpDeviationATRMult         = 1.10;
input double           InpConfirmBodyATRMult       = 0.18;
input double           InpRSIHigh                  = 66.0;
input double           InpRSILow                   = 34.0;
input int              InpRunBars                  = 3;
input double           InpCloseOffExtremeRatio     = 0.25;
input double           InpWickBodyRatioNeed        = 0.80;

input int              InpMaxTradesPerDay          = 3;
input int              InpMinBarsBetweenTrades     = 18;
input int              InpSameDirCooldownBars      = 36;

input int              InpNearStopAdversePoints    = 700;
input int              InpNearStopDistancePoints   = 60;
input int              InpNoProgressSeconds        = 180;
input int              InpNoProgressPoints         = 300;

input int              InpStage1TriggerPoints      = 4000;
input int              InpStage1LockPoints         = 1000;
input int              InpStage2TriggerPoints      = 4700;
input int              InpStage2LockPoints         = 3000;

input bool             InpOnePositionOnly          = true;
input long             InpMagic                    = 2026041014;
input bool             InpDebug                    = true;

datetime g_lastBarTime = 0;
int g_emaHandle = INVALID_HANDLE;
int g_rsiHandle = INVALID_HANDLE;
int g_atrHandle = INVALID_HANDLE;

datetime g_entryTickTime = 0;
double   g_bestProfitPoints = 0.0;
bool     g_nearStopArmed = false;

datetime g_lastTradeBarTime = 0;
datetime g_lastFailedSellBarTime = 0;
datetime g_lastFailedBuyBarTime  = 0;
int      g_tradesToday = 0;
int      g_tradeDayKey = -1;

string Sym(){ return (InpTradeSymbol == "" ? _Symbol : InpTradeSymbol); }
double Pt(){ return SymbolInfoDouble(Sym(), SYMBOL_POINT); }
int DigitsSym(){ return (int)SymbolInfoInteger(Sym(), SYMBOL_DIGITS); }
void Log(string msg){ if(InpDebug) Print(msg); }

bool ReadIndicatorValue(const int handle, const int shift, double &value)
{
   if(handle == INVALID_HANDLE) return false;
   double buf[];
   ArraySetAsSeries(buf, true);
   int copied = CopyBuffer(handle, 0, shift, 1, buf);
   if(copied != 1) return false;
   value = buf[0];
   return true;
}
bool GetEMA(const int shift, double &value){ return ReadIndicatorValue(g_emaHandle, shift, value); }
bool GetRSI(const int shift, double &value){ return ReadIndicatorValue(g_rsiHandle, shift, value); }
bool GetATR(const int shift, double &value){ return ReadIndicatorValue(g_atrHandle, shift, value); }

bool GetBar(const int shift, MqlRates &bar)
{
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int copied = CopyRates(Sym(), InpSignalTF, shift, 1, rates);
   if(copied != 1) return false;
   bar = rates[0];
   return true;
}

double BarRange(const MqlRates &r){ return r.high - r.low; }
double BarBody(const MqlRates &r){ return MathAbs(r.close - r.open); }
double UpperWick(const MqlRates &r){ return r.high - MathMax(r.open, r.close); }
double LowerWick(const MqlRates &r){ return MathMin(r.open, r.close) - r.low; }
bool IsBull(const MqlRates &r){ return r.close > r.open; }
bool IsBear(const MqlRates &r){ return r.close < r.open; }

bool IsNewBar()
{
   datetime t = iTime(Sym(), InpSignalTF, 0);
   if(t == 0) return false;
   if(t != g_lastBarTime)
   {
      g_lastBarTime = t;
      return true;
   }
   return false;
}

int BarDistance(datetime olderBarTime, datetime newerBarTime)
{
   int sec = PeriodSeconds(InpSignalTF);
   if(sec <= 0 || olderBarTime == 0 || newerBarTime <= olderBarTime) return 0;
   return (int)((newerBarTime - olderBarTime) / sec);
}

bool InTimeWindow()
{
   if(!InpUseTimeFilter) return true;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(InpStartHourGMT8 < InpEndHourGMT8)
      return (h >= InpStartHourGMT8 && h < InpEndHourGMT8);
   return (h >= InpStartHourGMT8 || h < InpEndHourGMT8);
}

bool HaveOpenPosition()
{
   if(!PositionSelect(Sym())) return false;
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   return (magic == InpMagic);
}

int DirectionRun(const int startShift, const int count)
{
   int bulls = 0, bears = 0;
   for(int i = startShift; i < startShift + count; i++)
   {
      MqlRates r;
      if(!GetBar(i, r)) return 0;
      if(IsBull(r)) bulls++;
      else if(IsBear(r)) bears++;
   }
   if(bulls >= count - 1) return 1;
   if(bears >= count - 1) return -1;
   return 0;
}

bool PriorUpperExtreme(const MqlRates &a, const MqlRates &b)
{
   return (a.close >= a.high - BarRange(a)*0.25 || b.close >= b.high - BarRange(b)*0.25);
}
bool PriorLowerExtreme(const MqlRates &a, const MqlRates &b)
{
   return (a.close <= a.low + BarRange(a)*0.25 || b.close <= b.low + BarRange(b)*0.25);
}

int DayKey(datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

void RefreshDailyCounter()
{
   int today = DayKey(TimeCurrent());
   if(today != g_tradeDayKey)
   {
      g_tradeDayKey = today;
      g_tradesToday = 0;
   }
}

bool DailyTradeLimitReached()
{
   RefreshDailyCounter();
   return (g_tradesToday >= InpMaxTradesPerDay);
}

bool SameDirSellCooldown()
{
   return (BarDistance(g_lastFailedSellBarTime, iTime(Sym(), InpSignalTF, 0)) < InpSameDirCooldownBars);
}

bool SameDirBuyCooldown()
{
   return (BarDistance(g_lastFailedBuyBarTime, iTime(Sym(), InpSignalTF, 0)) < InpSameDirCooldownBars);
}

bool MinSpacingActive()
{
   return (BarDistance(g_lastTradeBarTime, iTime(Sym(), InpSignalTF, 0)) < InpMinBarsBetweenTrades);
}

bool SellSignal(string &reason)
{
   MqlRates b1,b2,b3;
   double atr1, ema1, rsi1;
   if(!GetBar(1,b1) || !GetBar(2,b2) || !GetBar(3,b3)){ reason="SELL chk | no rates"; return false; }
   if(!GetATR(1,atr1) || !GetEMA(1,ema1) || !GetRSI(1,rsi1)){ reason="SELL chk | no indicators"; return false; }
   if(atr1 <= 0.0){ reason="SELL chk | atr<=0"; return false; }

   bool impulse = (BarRange(b2) >= atr1 * InpImpulseATRMult || BarRange(b3) >= atr1 * InpImpulseATRMult);
   bool runUp = (DirectionRun(2, InpRunBars) == 1);
   bool priorExtreme = PriorUpperExtreme(b2, b3);
   bool bodyOK = (BarBody(b1) >= atr1 * InpConfirmBodyATRMult);
   bool far = ((b1.close - ema1) >= atr1 * InpDeviationATRMult);
   bool rsiExtreme = (rsi1 >= InpRSIHigh);

   bool closeOffHigh = (b1.close <= b1.high - BarRange(b1) * InpCloseOffExtremeRatio);
   bool upperExhaust = (UpperWick(b1) >= BarBody(b1) * InpWickBodyRatioNeed);
   bool bearishBar = IsBear(b1);
   bool failHigher = (b1.high <= b2.high || b1.close < b2.close);

   int exhaustCount = 0;
   if(closeOffHigh) exhaustCount++;
   if(upperExhaust) exhaustCount++;
   if(bearishBar) exhaustCount++;
   if(failHigher) exhaustCount++;

   bool macroGate = (rsiExtreme || far);

   reason = StringFormat("SELL chk | imp=%d run=%d prior=%d macro=%d rsi=%.2f far=%d body=%d ex=%d cool=%d daylim=%d gap=%d atr=%.3f",
                         impulse, runUp, priorExtreme, macroGate, rsi1, far, bodyOK, exhaustCount,
                         SameDirSellCooldown(), DailyTradeLimitReached(), MinSpacingActive(), atr1);

   return (!SameDirSellCooldown() && !DailyTradeLimitReached() && !MinSpacingActive()
           && impulse && runUp && priorExtreme && bodyOK && macroGate && exhaustCount >= 1);
}

bool BuySignal(string &reason)
{
   MqlRates b1,b2,b3;
   double atr1, ema1, rsi1;
   if(!GetBar(1,b1) || !GetBar(2,b2) || !GetBar(3,b3)){ reason="BUY chk | no rates"; return false; }
   if(!GetATR(1,atr1) || !GetEMA(1,ema1) || !GetRSI(1,rsi1)){ reason="BUY chk | no indicators"; return false; }
   if(atr1 <= 0.0){ reason="BUY chk | atr<=0"; return false; }

   bool impulse = (BarRange(b2) >= atr1 * InpImpulseATRMult || BarRange(b3) >= atr1 * InpImpulseATRMult);
   bool runDn = (DirectionRun(2, InpRunBars) == -1);
   bool priorExtreme = PriorLowerExtreme(b2, b3);
   bool bodyOK = (BarBody(b1) >= atr1 * InpConfirmBodyATRMult);
   bool far = ((ema1 - b1.close) >= atr1 * InpDeviationATRMult);
   bool rsiExtreme = (rsi1 <= InpRSILow);

   bool closeOffLow = (b1.close >= b1.low + BarRange(b1) * InpCloseOffExtremeRatio);
   bool lowerExhaust = (LowerWick(b1) >= BarBody(b1) * InpWickBodyRatioNeed);
   bool bullishBar = IsBull(b1);
   bool failLower = (b1.low >= b2.low || b1.close > b2.close);

   int exhaustCount = 0;
   if(closeOffLow) exhaustCount++;
   if(lowerExhaust) exhaustCount++;
   if(bullishBar) exhaustCount++;
   if(failLower) exhaustCount++;

   bool macroGate = (rsiExtreme || far);

   reason = StringFormat("BUY chk | imp=%d run=%d prior=%d macro=%d rsi=%.2f far=%d body=%d ex=%d cool=%d daylim=%d gap=%d atr=%.3f",
                         impulse, runDn, priorExtreme, macroGate, rsi1, far, bodyOK, exhaustCount,
                         SameDirBuyCooldown(), DailyTradeLimitReached(), MinSpacingActive(), atr1);

   return (!SameDirBuyCooldown() && !DailyTradeLimitReached() && !MinSpacingActive()
           && impulse && runDn && priorExtreme && bodyOK && macroGate && exhaustCount >= 1);
}

bool SendSell()
{
   double bid = SymbolInfoDouble(Sym(), SYMBOL_BID);
   double point = Pt();
   if(bid <= 0.0 || point <= 0.0) return false;

   double sl = NormalizeDouble(bid + InpStopLossPoints * point, DigitsSym());
   double tp = NormalizeDouble(bid - InpTakeProfitPoints * point, DigitsSym());

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(50);
   bool ok = trade.Sell(InpLots, Sym(), bid, sl, tp, "Luodai_v14_sell");
   if(ok)
   {
      RefreshDailyCounter();
      g_tradesToday++;
      g_entryTickTime = TimeCurrent();
      g_bestProfitPoints = 0.0;
      g_nearStopArmed = false;
      g_lastTradeBarTime = iTime(Sym(), InpSignalTF, 0);
      Log(StringFormat("SELL sent | price=%.3f sl=%.3f tp=%.3f dayTrades=%d", bid, sl, tp, g_tradesToday));
   }
   else
      Log(StringFormat("SELL failed | ret=%d err=%d", trade.ResultRetcode(), GetLastError()));
   return ok;
}

bool SendBuy()
{
   double ask = SymbolInfoDouble(Sym(), SYMBOL_ASK);
   double point = Pt();
   if(ask <= 0.0 || point <= 0.0) return false;

   double sl = NormalizeDouble(ask - InpStopLossPoints * point, DigitsSym());
   double tp = NormalizeDouble(ask + InpTakeProfitPoints * point, DigitsSym());

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetDeviationInPoints(50);
   bool ok = trade.Buy(InpLots, Sym(), ask, sl, tp, "Luodai_v14_buy");
   if(ok)
   {
      RefreshDailyCounter();
      g_tradesToday++;
      g_entryTickTime = TimeCurrent();
      g_bestProfitPoints = 0.0;
      g_nearStopArmed = false;
      g_lastTradeBarTime = iTime(Sym(), InpSignalTF, 0);
      Log(StringFormat("BUY sent | price=%.3f sl=%.3f tp=%.3f dayTrades=%d", ask, sl, tp, g_tradesToday));
   }
   else
      Log(StringFormat("BUY failed | ret=%d err=%d", trade.ResultRetcode(), GetLastError()));
   return ok;
}

bool ArmNearStop(string why)
{
   if(!PositionSelect(Sym())) return false;
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(magic != InpMagic) return false;

   ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double tp = PositionGetDouble(POSITION_TP);
   double bid = SymbolInfoDouble(Sym(), SYMBOL_BID);
   double ask = SymbolInfoDouble(Sym(), SYMBOL_ASK);
   double point = Pt();
   if(point <= 0.0) return false;

   double newSL = 0.0;
   if(type == POSITION_TYPE_BUY)
      newSL = NormalizeDouble(bid - InpNearStopDistancePoints * point, DigitsSym());
   else if(type == POSITION_TYPE_SELL)
      newSL = NormalizeDouble(ask + InpNearStopDistancePoints * point, DigitsSym());
   else
      return false;

   bool ok = trade.PositionModify(Sym(), newSL, tp);
   if(ok)
   {
      g_nearStopArmed = true;
      datetime nowBar = iTime(Sym(), InpSignalTF, 0);
      if(type == POSITION_TYPE_SELL) g_lastFailedSellBarTime = nowBar;
      if(type == POSITION_TYPE_BUY)  g_lastFailedBuyBarTime  = nowBar;
      Log("ONE SHOT NEAR STOP | " + why + " | newSL=" + DoubleToString(newSL, DigitsSym()));
      return true;
   }

   Log(StringFormat("ONE SHOT NEAR STOP failed | %s | ret=%d err=%d", why, trade.ResultRetcode(), GetLastError()));
   return false;
}

void ManagePositionTick()
{
   if(!PositionSelect(Sym())) return;
   long magic = (long)PositionGetInteger(POSITION_MAGIC);
   if(magic != InpMagic) return;

   ENUM_POSITION_TYPE type = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE);
   double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
   double sl = PositionGetDouble(POSITION_SL);
   double tp = PositionGetDouble(POSITION_TP);
   double bid = SymbolInfoDouble(Sym(), SYMBOL_BID);
   double ask = SymbolInfoDouble(Sym(), SYMBOL_ASK);
   double point = Pt();
   if(point <= 0.0) return;

   double profitPoints = 0.0;
   if(type == POSITION_TYPE_BUY) profitPoints = (bid - openPrice) / point;
   else if(type == POSITION_TYPE_SELL) profitPoints = (openPrice - ask) / point;
   else return;

   if(profitPoints > g_bestProfitPoints)
      g_bestProfitPoints = profitPoints;

   if(!g_nearStopArmed && profitPoints <= -InpNearStopAdversePoints)
   {
      ArmNearStop("tick adverse");
      return;
   }

   if(!g_nearStopArmed && g_entryTickTime > 0)
   {
      int heldSec = (int)(TimeCurrent() - g_entryTickTime);
      if(heldSec >= InpNoProgressSeconds && g_bestProfitPoints < InpNoProgressPoints)
      {
         ArmNearStop("tick no progress");
         return;
      }
   }

   double desiredSL = sl;
   bool needModify = false;

   if(type == POSITION_TYPE_BUY)
   {
      if(profitPoints >= InpStage2TriggerPoints)
      {
         double stage2 = NormalizeDouble(openPrice + InpStage2LockPoints * point, DigitsSym());
         if(sl == 0.0 || sl < stage2){ desiredSL = stage2; needModify = true; }
      }
      else if(profitPoints >= InpStage1TriggerPoints)
      {
         double stage1 = NormalizeDouble(openPrice + InpStage1LockPoints * point, DigitsSym());
         if(sl == 0.0 || sl < stage1){ desiredSL = stage1; needModify = true; }
      }
   }
   else if(type == POSITION_TYPE_SELL)
   {
      if(profitPoints >= InpStage2TriggerPoints)
      {
         double stage2 = NormalizeDouble(openPrice - InpStage2LockPoints * point, DigitsSym());
         if(sl == 0.0 || sl > stage2){ desiredSL = stage2; needModify = true; }
      }
      else if(profitPoints >= InpStage1TriggerPoints)
      {
         double stage1 = NormalizeDouble(openPrice - InpStage1LockPoints * point, DigitsSym());
         if(sl == 0.0 || sl > stage1){ desiredSL = stage1; needModify = true; }
      }
   }

   if(needModify)
   {
      if(trade.PositionModify(Sym(), desiredSL, tp))
         Log(StringFormat("Protect moved | open=%.3f oldSL=%.3f newSL=%.3f profitPts=%.0f", openPrice, sl, desiredSL, profitPoints));
      else
         Log(StringFormat("Protect modify failed | ret=%d err=%d desiredSL=%.3f", trade.ResultRetcode(), GetLastError(), desiredSL));
   }
}

int OnInit()
{
   trade.SetExpertMagicNumber(InpMagic);
   g_emaHandle = iMA(Sym(), InpSignalTF, InpEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
   g_rsiHandle = iRSI(Sym(), InpSignalTF, InpRSIPeriod, PRICE_CLOSE);
   g_atrHandle = iATR(Sym(), InpSignalTF, InpATRPeriod);

   if(g_emaHandle == INVALID_HANDLE || g_rsiHandle == INVALID_HANDLE || g_atrHandle == INVALID_HANDLE)
   {
      Print("Indicator handle init failed");
      return INIT_FAILED;
   }

   RefreshDailyCounter();
   Print(StringFormat("Luodai v14 initialized on %s TF=%s", Sym(), EnumToString(InpSignalTF)));
   return INIT_SUCCEEDED;
}

void OnDeinit(const int reason)
{
   if(g_emaHandle != INVALID_HANDLE) IndicatorRelease(g_emaHandle);
   if(g_rsiHandle != INVALID_HANDLE) IndicatorRelease(g_rsiHandle);
   if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
}

void OnTick()
{
   ManagePositionTick();

   if(!IsNewBar()) return;

   if(InpOnePositionOnly && HaveOpenPosition())
   {
      Log("Skip: existing position");
      return;
   }

   if(!InTimeWindow())
   {
      Log("Skip: outside time filter");
      return;
   }

   string sellReason = "", buyReason = "";
   bool sell = SellSignal(sellReason);
   bool buy  = BuySignal(buyReason);

   Log(sellReason);
   Log(buyReason);

   if(sell && !buy)
   {
      SendSell();
      return;
   }
   if(buy && !sell)
   {
      SendBuy();
      return;
   }

   Log("New bar: no signal");
}

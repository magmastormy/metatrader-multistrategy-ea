// Injected snapshot state (risk / performance / python bridge / AI adapters) and
// the JSON sections serialized from it. Owns every field fed to the
// CDashboardBridge Set*Data injectors.
#property copyright "Copyright 2025"
#property link      ""
#property version   "1.00"
#property strict

#ifndef CORE_DASHBRIDGE_PROTOCOL_MQH
#define CORE_DASHBRIDGE_PROTOCOL_MQH

#include "DashBridgeTypes.mqh"

class CDashBridgeProtocol
{
private:
   double m_riskActiveRiskPerTrade;
   double m_riskDailyRiskUsed;
   double m_riskDailyEntryRisk;
   double m_riskDailyMtmLoss;
   double m_riskOpenExposure;
   double m_riskMaxDailyRisk;
   double m_riskPortfolioRisk;
   double m_riskCurrentDrawdown;
   bool   m_riskConservativeMode;
   bool   m_riskEmergencyMode;
   int    m_riskGateApproved;
   int    m_riskGateRejected;

   int    m_perfTotalTrades;
   double m_perfWinRate;
   double m_perfProfitFactor;
   double m_perfSharpeRatio;
   double m_perfMaxDrawdown;
   double m_perfRecoveryFactor;
   double m_perfNetProfit;
   double m_perfAvgWin;
   double m_perfAvgLoss;

   bool   m_pyConnected;
   string m_pyVersion;
   int    m_pyRequests;
   int    m_pyOk;
   int    m_pyErrors;

   bool   m_aiNnActive;
   string m_aiNnSignal;
   double m_aiNnConf;
   int    m_aiNnLabels;
   int    m_aiNnSteps;
   double m_aiNnConformalQ;
   double m_aiNnConformalAlpha;
   int    m_aiNnAssetClass;
   double m_aiNnBarrierK;
   int    m_aiNnBarrierVertBars;
   int    m_aiNnTradeLinked;
   bool   m_aiNnNormReady;
   string m_aiRegime;
   double m_aiRegimeTrend;
   double m_aiRegimeRange;
   double m_aiRegimeVolatile;
   double m_aiRegimeSpike;
   int    m_aiMetaFeatures;
   int    m_aiMetaCooldown;
   int    m_aiMetaEarlyStop;
   double m_aiMetaWinRate;
   double m_aiMetaAvgConf;
   int    m_aiMetaSamplesSince;

   string m_executionMode;
   string m_strategiesJson;
   string m_consensusJson;
   string m_scalpJson;

public:
                     CDashBridgeProtocol();

   // Restore every injected field to its construction-time default
   void              Reset();

   // Snapshot injectors: call from the main loop before PushState.
   void              SetAIData(bool nnActive, const string &nnSignal, double nnConf,
                               int nnLabels, int nnSteps, double nnConformalQ, double nnConformalAlpha,
                               int nnAssetClass, double nnBarrierK, int nnBarrierVertBars,
                               int nnTradeLinked, bool nnNormReady,
                               const string &regime, double regimeTrend, double regimeRange,
                               double regimeVolatile, double regimeSpike,
                               int metaFeatures, int metaCooldown, int metaEarlyStop,
                               double metaWinRate, double metaAvgConf, int metaSamplesSince);

   void              SetRiskData(double activeRiskPerTrade, double dailyRiskUsed,
                                 double dailyEntryRisk, double dailyMtmLoss,
                                 double openExposure, double maxDailyRisk,
                                 double portfolioRisk, double currentDrawdown,
                                 bool conservativeMode, bool emergencyMode,
                                 int gateApproved, int gateRejected);

   void              SetPerformanceData(int totalTrades, double winRate, double profitFactor,
                                        double sharpeRatio, double maxDrawdown, double recoveryFactor,
                                        double netProfit, double avgWin, double avgLoss);

   void              SetPythonBridgeData(bool connected, const string &version,
                                         int requests, int ok, int errors);

   void              ClearAIData() { m_aiNnActive = false; }

   void              SetRuntimeData(const string &executionMode, const string &strategiesJson,
                                     const string &consensusJson, const string &scalpJson);

   string            BuildRiskJson() const;
   string            BuildPerformanceJson() const;
   string            BuildAIJson() const;
   string            BuildPythonBridgeJson() const;
   string            BuildStrategiesJson() const { return m_strategiesJson; }
   string            BuildConsensusJson() const { return m_consensusJson; }
   string            BuildScalpJson() const { return m_scalpJson; }
   string            BuildExecutionModeJson() const;
};

CDashBridgeProtocol::CDashBridgeProtocol()
{
   Reset();
}

void CDashBridgeProtocol::Reset()
{
   m_riskActiveRiskPerTrade = 0.0;
   m_riskDailyRiskUsed = 0.0;
   m_riskDailyEntryRisk = 0.0;
   m_riskDailyMtmLoss = 0.0;
   m_riskOpenExposure = 0.0;
   m_riskMaxDailyRisk = 0.0;
   m_riskPortfolioRisk = 0.0;
   m_riskCurrentDrawdown = 0.0;
   m_riskConservativeMode = false;
   m_riskEmergencyMode = false;
   m_riskGateApproved = 0;
   m_riskGateRejected = 0;

   m_perfTotalTrades = 0;
   m_perfWinRate = 0.0;
   m_perfProfitFactor = 0.0;
   m_perfSharpeRatio = 0.0;
   m_perfMaxDrawdown = 0.0;
   m_perfRecoveryFactor = 0.0;
   m_perfNetProfit = 0.0;
   m_perfAvgWin = 0.0;
   m_perfAvgLoss = 0.0;

   m_pyConnected = false;
   m_pyVersion = "";
   m_pyRequests = 0;
   m_pyOk = 0;
   m_pyErrors = 0;

   m_aiNnActive = false;
   m_aiNnSignal = "NONE";
   m_aiNnConf = 0.0;
   m_aiNnLabels = 0;
   m_aiNnSteps = 0;
   m_aiNnConformalQ = 0.0;
   m_aiNnConformalAlpha = -1.0;
   m_aiNnAssetClass = -1;
   m_aiNnBarrierK = -1.0;
   m_aiNnBarrierVertBars = -1;
   m_aiNnTradeLinked = 0;
   m_aiNnNormReady = false;
   m_aiRegime = "UNKNOWN";
   m_aiRegimeTrend = -1.0;
   m_aiRegimeRange = -1.0;
   m_aiRegimeVolatile = -1.0;
   m_aiRegimeSpike = -1.0;
   m_aiMetaFeatures = 0;
   m_aiMetaCooldown = 0;
   m_aiMetaEarlyStop = 0;
   m_aiMetaWinRate = -1.0;
   m_aiMetaAvgConf = -1.0;
   m_aiMetaSamplesSince = 0;

   m_executionMode = "UNKNOWN";
   m_strategiesJson = "\"strategies\":[]";
   m_consensusJson = "\"consensus\":{\"symbols\":{}}";
   m_scalpJson = "\"scalp\":{\"available\":false}";
}

void CDashBridgeProtocol::SetAIData(bool nnActive, const string &nnSignal, double nnConf,
                                    int nnLabels, int nnSteps, double nnConformalQ, double nnConformalAlpha,
                                    int nnAssetClass, double nnBarrierK, int nnBarrierVertBars,
                                    int nnTradeLinked, bool nnNormReady,
                                    const string &regime, double regimeTrend, double regimeRange,
                                    double regimeVolatile, double regimeSpike,
                                    int metaFeatures, int metaCooldown, int metaEarlyStop,
                                    double metaWinRate, double metaAvgConf, int metaSamplesSince)
{
   m_aiNnActive = nnActive;
   m_aiNnSignal = nnSignal;
   m_aiNnConf = nnConf;
   m_aiNnLabels = nnLabels;
   m_aiNnSteps = nnSteps;
   m_aiNnConformalQ = nnConformalQ;
   m_aiNnConformalAlpha = nnConformalAlpha;
   m_aiNnAssetClass = nnAssetClass;
   m_aiNnBarrierK = nnBarrierK;
   m_aiNnBarrierVertBars = nnBarrierVertBars;
   m_aiNnTradeLinked = nnTradeLinked;
   m_aiNnNormReady = nnNormReady;
   m_aiRegime = regime;
   m_aiRegimeTrend = regimeTrend;
   m_aiRegimeRange = regimeRange;
   m_aiRegimeVolatile = regimeVolatile;
   m_aiRegimeSpike = regimeSpike;
   m_aiMetaFeatures = metaFeatures;
   m_aiMetaCooldown = metaCooldown;
   m_aiMetaEarlyStop = metaEarlyStop;
   m_aiMetaWinRate = metaWinRate;
   m_aiMetaAvgConf = metaAvgConf;
   m_aiMetaSamplesSince = metaSamplesSince;
}

void CDashBridgeProtocol::SetRiskData(double activeRiskPerTrade, double dailyRiskUsed,
                                      double dailyEntryRisk, double dailyMtmLoss,
                                      double openExposure, double maxDailyRisk,
                                      double portfolioRisk, double currentDrawdown,
                                      bool conservativeMode, bool emergencyMode,
                                      int gateApproved, int gateRejected)
{
   m_riskActiveRiskPerTrade = activeRiskPerTrade;
   m_riskDailyRiskUsed = dailyRiskUsed;
   m_riskDailyEntryRisk = dailyEntryRisk;
   m_riskDailyMtmLoss = dailyMtmLoss;
   m_riskOpenExposure = openExposure;
   m_riskMaxDailyRisk = maxDailyRisk;
   m_riskPortfolioRisk = portfolioRisk;
   m_riskCurrentDrawdown = currentDrawdown;
   m_riskConservativeMode = conservativeMode;
   m_riskEmergencyMode = emergencyMode;
   m_riskGateApproved = gateApproved;
   m_riskGateRejected = gateRejected;
}

void CDashBridgeProtocol::SetPerformanceData(int totalTrades, double winRate, double profitFactor,
                                             double sharpeRatio, double maxDrawdown, double recoveryFactor,
                                             double netProfit, double avgWin, double avgLoss)
{
   m_perfTotalTrades = totalTrades;
   m_perfWinRate = winRate;
   m_perfProfitFactor = profitFactor;
   m_perfSharpeRatio = sharpeRatio;
   m_perfMaxDrawdown = maxDrawdown;
   m_perfRecoveryFactor = recoveryFactor;
   m_perfNetProfit = netProfit;
   m_perfAvgWin = avgWin;
   m_perfAvgLoss = avgLoss;
}

void CDashBridgeProtocol::SetPythonBridgeData(bool connected, const string &version,
                                              int requests, int ok, int errors)
{
   m_pyConnected = connected;
   m_pyVersion = version;
   m_pyRequests = requests;
   m_pyOk = ok;
   m_pyErrors = errors;
}

void CDashBridgeProtocol::SetRuntimeData(const string &executionMode, const string &strategiesJson,
                                        const string &consensusJson, const string &scalpJson)
{
   m_executionMode = executionMode;
   m_strategiesJson = strategiesJson;
   m_consensusJson = consensusJson;
   m_scalpJson = scalpJson;
}

string CDashBridgeProtocol::BuildRiskJson() const
{
   string json = "\"risk\":{";
   json += "\"active_risk_per_trade_pct\":" + DoubleToString(m_riskActiveRiskPerTrade, 2) + ",";
   json += "\"daily_risk_used_pct\":" + DoubleToString(m_riskDailyRiskUsed, 2) + ",";
   json += "\"daily_entry_risk_pct\":" + DoubleToString(m_riskDailyEntryRisk, 2) + ",";
   json += "\"daily_mtm_loss_pct\":" + DoubleToString(m_riskDailyMtmLoss, 2) + ",";
   json += "\"open_exposure_pct\":" + DoubleToString(m_riskOpenExposure, 2) + ",";
   json += "\"max_daily_risk_pct\":" + DoubleToString(m_riskMaxDailyRisk, 2) + ",";
   json += "\"portfolio_risk_pct\":" + DoubleToString(m_riskPortfolioRisk, 2) + ",";
   json += "\"current_drawdown_pct\":" + DoubleToString(m_riskCurrentDrawdown, 2) + ",";
   json += "\"conservative_mode\":" + (m_riskConservativeMode ? "true" : "false") + ",";
   json += "\"emergency_mode\":" + (m_riskEmergencyMode ? "true" : "false") + ",";
   json += "\"gate_approved\":" + IntegerToString(m_riskGateApproved) + ",";
   json += "\"gate_rejected\":" + IntegerToString(m_riskGateRejected);
   json += "}";
   return json;
}

string CDashBridgeProtocol::BuildPerformanceJson() const
{
   string json = "\"performance\":{";
   json += "\"total_trades\":" + IntegerToString(m_perfTotalTrades) + ",";
   json += "\"win_rate\":" + DoubleToString(m_perfWinRate, 2) + ",";
   json += "\"profit_factor\":" + DoubleToString(m_perfProfitFactor, 2) + ",";
   json += "\"sharpe_ratio\":" + DoubleToString(m_perfSharpeRatio, 2) + ",";
   json += "\"max_drawdown\":" + DoubleToString(m_perfMaxDrawdown, 2) + ",";
   json += "\"recovery_factor\":" + DoubleToString(m_perfRecoveryFactor, 2) + ",";
   json += "\"net_profit\":" + DoubleToString(m_perfNetProfit, 2) + ",";
   json += "\"avg_win\":" + DoubleToString(m_perfAvgWin, 2) + ",";
   json += "\"avg_loss\":" + DoubleToString(m_perfAvgLoss, 2);
   json += "}";
   return json;
}

string CDashBridgeProtocol::BuildAIJson() const
{
   string json = "\"ai\":{";
   json += "\"onnx\":{\"active\":false},";
   json += "\"ensemble\":{\"active\":false},";
   json += "\"transformer\":{\"active\":false},";

   if(!m_aiNnActive)
      return json + "\"neural_net\":{\"active\":false}}";

   json += "\"neural_net\":{";
   json += "\"active\":true,";
   json += "\"signal\":\"" + CDashBridgeJson::EscapeJsonString(m_aiNnSignal) + "\",";
   json += "\"confidence\":" + DoubleToString(m_aiNnConf, 4) + ",";
   json += "\"labels_resolved\":" + IntegerToString(m_aiNnLabels) + ",";
   json += "\"training_steps\":" + IntegerToString(m_aiNnSteps) + ",";
   json += "\"conformal_quantile\":" + DoubleToString(m_aiNnConformalQ, 4) + ",";
   json += "\"asset_class\":" + IntegerToString(m_aiNnAssetClass) + ",";
   json += "\"barrier_k\":" + DoubleToString(m_aiNnBarrierK, 2) + ",";
   json += "\"barrier_vert_bars\":" + IntegerToString(m_aiNnBarrierVertBars) + ",";
   json += "\"trade_linked_labels\":" + IntegerToString(m_aiNnTradeLinked) + ",";
   json += "\"normalization_ready\":" + (m_aiNnNormReady ? "true" : "false");
   if(m_aiNnConformalAlpha >= 0.0 && MathIsValidNumber(m_aiNnConformalAlpha))
      json += ",\"conformal_alpha\":" + DoubleToString(m_aiNnConformalAlpha, 4);
   json += "},";

   json += "\"regime\":{\"current\":\"" + CDashBridgeJson::EscapeJsonString(m_aiRegime) + "\"";
   if(m_aiRegimeTrend >= 0.0 && MathIsValidNumber(m_aiRegimeTrend))
   {
      json += ",\"trend_prob\":" + DoubleToString(m_aiRegimeTrend, 4);
   }
   if(m_aiRegimeRange >= 0.0 && MathIsValidNumber(m_aiRegimeRange))
   {
      json += ",\"range_prob\":" + DoubleToString(m_aiRegimeRange, 4);
   }
   if(m_aiRegimeVolatile >= 0.0 && MathIsValidNumber(m_aiRegimeVolatile))
   {
      json += ",\"volatile_prob\":" + DoubleToString(m_aiRegimeVolatile, 4);
   }
   if(m_aiRegimeSpike >= 0.0 && MathIsValidNumber(m_aiRegimeSpike))
      json += ",\"spike_prob\":" + DoubleToString(m_aiRegimeSpike, 4);
   json += "},";

   json += "\"meta_labeler\":{";
   json += "\"features\":" + IntegerToString(m_aiMetaFeatures) + ",";
   json += "\"cooldown\":" + IntegerToString(m_aiMetaCooldown) + ",";
   json += "\"early_stop_patience\":" + IntegerToString(m_aiMetaEarlyStop) + ",";
   json += "\"samples_since_train\":" + IntegerToString(m_aiMetaSamplesSince);
   if(m_aiMetaWinRate >= 0.0 && MathIsValidNumber(m_aiMetaWinRate))
      json += ",\"recent_win_rate\":" + DoubleToString(m_aiMetaWinRate, 4);
   if(m_aiMetaAvgConf >= 0.0 && MathIsValidNumber(m_aiMetaAvgConf))
      json += ",\"recent_avg_confidence\":" + DoubleToString(m_aiMetaAvgConf, 4);
   json += "}}";
   return json;
}

string CDashBridgeProtocol::BuildExecutionModeJson() const
{
   return "\"execution_mode\":\"" + CDashBridgeJson::EscapeJsonString(m_executionMode) + "\"";
}

string CDashBridgeProtocol::BuildPythonBridgeJson() const
{
   string json = "\"python_bridge\":{";
   json += "\"connected\":" + (m_pyConnected ? "true" : "false") + ",";
   json += "\"version\":\"" + CDashBridgeJson::EscapeJsonString(m_pyVersion) + "\",";
   json += "\"requests\":" + IntegerToString(m_pyRequests) + ",";
   json += "\"ok\":" + IntegerToString(m_pyOk) + ",";
   json += "\"errors\":" + IntegerToString(m_pyErrors);
   json += "}";
   return json;
}

#endif // CORE_DASHBRIDGE_PROTOCOL_MQH

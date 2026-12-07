// Execution-quality telemetry: the counters that used to live in CTradeManager's
// m_execMetrics block, with UpdateExecutionMetrics as the single ingest point.
// Held BY VALUE by CTradeManager, which keeps thin forwarders at the original signatures.
// No back-pointer: the two log-emitting bodies take the log level and the slippage display
// values as parameters, so this module has no dependency on CTradeManager.
// ExecutionQualityMetrics is the top-level struct from TradeTypes.mqh, field-for-field the
// old nested one.
#property copyright "Copyright 2024, Windsurf AI"
#property link      "https://www.windsurf.ai"
#property strict

#ifndef CORE_TRADING_EXECUTION_QUALITY_TRACKER_MQH
#define CORE_TRADING_EXECUTION_QUALITY_TRACKER_MQH

#include "TradeTypes.mqh"            // ExecutionQualityMetrics, STradeExecutionReceipt
#include "TradeSpreadCostModel.mqh"  // Phase D T1: CTradeSpreadCostModel::CalculateSpreadCost

// Owns the execution-quality counters and every reader of them.
class CExecutionQualityTracker
{
private:
    ExecutionQualityMetrics m_execMetrics;

public:
    CExecutionQualityTracker()
    {
        // Verbatim replacement for the ZeroMemory(m_execMetrics) that used
        // to run in CTradeManager's constructor.
        ZeroMemory(m_execMetrics);
    }

    //--- Narrow read accessors (used by the reader retained in CTradeManager)
    int      TotalOrders(void)         const { return m_execMetrics.totalOrders; }
    int      FilledOrders(void)        const { return m_execMetrics.filledOrders; }
    int      PartialFills(void)        const { return m_execMetrics.partialFills; }
    int      RejectedOrders(void)      const { return m_execMetrics.rejectedOrders; }
    double   TotalSlippagePoints(void) const { return m_execMetrics.totalSlippagePoints; }
    double   TotalSpreadCost(void)     const { return m_execMetrics.totalSpreadCost; }
    double   TotalLatencyMs(void)      const { return m_execMetrics.totalLatencyMs; }
    double   MaxSlippagePoints(void)   const { return m_execMetrics.maxSlippagePoints; }
    double   MaxLatencyMs(void)        const { return m_execMetrics.maxLatencyMs; }
    datetime LastUpdateTime(void)      const { return m_execMetrics.lastUpdateTime; }

    void GetExecutionQualityMetrics(int &totalOrders, int &filledOrders, int &partialFills, int &rejectedOrders,
                                     double &avgSlippagePoints, double &avgLatencyMs, double &fillRate)
    {
        totalOrders = m_execMetrics.totalOrders;
        filledOrders = m_execMetrics.filledOrders;
        partialFills = m_execMetrics.partialFills;
        rejectedOrders = m_execMetrics.rejectedOrders;

        if(m_execMetrics.filledOrders > 0)
        {
            avgSlippagePoints = m_execMetrics.totalSlippagePoints / m_execMetrics.filledOrders;
            avgLatencyMs = m_execMetrics.totalLatencyMs / m_execMetrics.filledOrders;
        }
        else
        {
            avgSlippagePoints = 0.0;
            avgLatencyMs = 0.0;
        }

        if(m_execMetrics.totalOrders > 0)
        {
            fillRate = (double)m_execMetrics.filledOrders / m_execMetrics.totalOrders * 100.0;
        }
        else
        {
            fillRate = 0.0;
        }
    }

    void GetExecutionQualitySummary(string &summary, const int logLevel)
    {
        if(logLevel < 3)
        {
            summary = "";
            return;
        }
        int total, filled, partial, rejected;
        double avgSlippage, avgLatency, fillRate;
        GetExecutionQualityMetrics(total, filled, partial, rejected, avgSlippage, avgLatency, fillRate);

        summary = StringFormat("[EXECUTION-QUALITY] Total: %d | Filled: %d | Partial: %d | Rejected: %d | "
                              "Fill Rate: %.1f%% | Avg Slippage: %.1f pts | Avg Latency: %.0f ms | "
                              "Max Slippage: %.1f pts | Max Latency: %.0f ms",
                              total, filled, partial, rejected, fillRate, avgSlippage, avgLatency,
                              m_execMetrics.maxSlippagePoints, m_execMetrics.maxLatencyMs);
    }

    void ResetExecutionMetrics()
    {
        ZeroMemory(m_execMetrics);
    }


    // Execution metrics update - the single ingest point for this subsystem
    void UpdateExecutionMetrics(const STradeExecutionReceipt &receipt)
    {
        m_execMetrics.totalOrders++;

        if(receipt.accepted)
        {
            m_execMetrics.filledOrders++;

            if(receipt.partialFill)
            {
                m_execMetrics.partialFills++;
            }

            // Track slippage
            if(receipt.slippagePoints > 0.0)
            {
                m_execMetrics.totalSlippagePoints += receipt.slippagePoints;
                if(receipt.slippagePoints > m_execMetrics.maxSlippagePoints)
                {
                    m_execMetrics.maxSlippagePoints = receipt.slippagePoints;
                }
            }

            // Track latency
            if(receipt.roundTripMs > 0)
            {
                m_execMetrics.totalLatencyMs += (double)receipt.roundTripMs;
                if((double)receipt.roundTripMs > m_execMetrics.maxLatencyMs)
                {
                    m_execMetrics.maxLatencyMs = (double)receipt.roundTripMs;
                }
            }

            // Track spread cost
            double spreadCost = CTradeSpreadCostModel::CalculateSpreadCost(receipt.symbol, receipt.filledVolume);
            if(spreadCost > 0.0)
            {
                m_execMetrics.totalSpreadCost += spreadCost;
            }
        }
        else
        {
            m_execMetrics.rejectedOrders++;
        }

        m_execMetrics.lastUpdateTime = TimeCurrent();
    }
};

#endif // CORE_TRADING_EXECUTION_QUALITY_TRACKER_MQH

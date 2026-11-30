// OrderSendAsync submission, confirmation, timeout and persistence
// CTradeManager holds this class BY VALUE and forwards the original public signatures;
// it owns m_pendingAsyncTrades[], m_maxPendingAsync and m_asyncModeEnabled.
// The split sits at SendTradeAsync: guards needing only async state live here, while
// CTradeManager resolves volume/price/preflight and hands the values to SubmitAsync().
// Execution-quality accounting runs on the caller's CExecutionQualityTracker, passed in by reference.
#property copyright "Copyright 2024, Windsurf AI"
#property link      "https://www.windsurf.ai"
#property strict

#ifndef CORE_TRADING_TRADE_MGR_ASYNC_EXECUTOR_MQH
#define CORE_TRADING_TRADE_MGR_ASYNC_EXECUTOR_MQH

#include "TradeTypes.mqh"
#include "TradeDescriptor.mqh"
#include "ExecutionQualityTracker.mqh"
#include "../Risk/UnifiedRiskManager.mqh"

#define ASYNC_RECONCILE_MAX_ATTEMPTS 20

class CTradeMgrAsyncExecutor
{
private:
    SAsyncTradeRequest m_pendingAsyncTrades[];  // Dynamic array of pending async confirmations
    SAsyncTradeRequest m_quarantineTrades[];    // Quarantine list for unresolved orders awaiting broker history
    SAsyncTradeRequest m_resolvedSynchronous[];
    CUnifiedRiskManager* m_executionRiskManager;
    string             m_seenIdempotencyKeys[];
    int                m_maxPendingAsync;       // Maximum pending async trades (default 10)
    bool               m_asyncModeEnabled;      // Whether async mode is active
    bool               m_asyncReplayComplete;
    ulong              m_requestSequence;

    string BuildRequestId(const ulong magic)
    {
        m_requestSequence++;
        return StringFormat("%I64d_%I64u_%I64d_%d_%u_%I64u",
                            AccountInfoInteger(ACCOUNT_LOGIN), magic, ChartID(),
                            (int)TimeCurrent(), GetTickCount(), m_requestSequence);
    }

    static bool SameAnonymousIntent(const SAsyncTradeRequest &first,
                                    const SAsyncTradeRequest &second)
    {
        double point = SymbolInfoDouble(first.symbol, SYMBOL_POINT);
        double priceTolerance = (point > 0.0 && MathIsValidNumber(point)) ? point * 1e-6 : 1e-15;
        return first.requestId != second.requestId && first.ticket == 0 && second.ticket == 0 &&
               first.symbol == second.symbol && first.magic == second.magic &&
               first.orderType == second.orderType && first.comment == second.comment &&
               MathAbs(first.lot - second.lot) <= 1e-8 &&
               MathAbs(first.sl - second.sl) <= priceTolerance &&
               MathAbs(first.tp - second.tp) <= priceTolerance;
    }

    static bool JournalIdentityMatches(const SAsyncTradeRequest &first,
                                       const SAsyncTradeRequest &second)
    {
        return first.requestId == second.requestId &&
               first.idempotencyKey == second.idempotencyKey &&
               first.symbol == second.symbol && first.orderType == second.orderType &&
               first.lot == second.lot && first.price == second.price &&
               first.sl == second.sl && first.tp == second.tp &&
               first.magic == second.magic && first.submitTime == second.submitTime &&
               first.comment == second.comment &&
               first.riskReservedPct == second.riskReservedPct &&
               first.executionSource == second.executionSource &&
               first.reservationOwnerTag == second.reservationOwnerTag;
    }

    static bool JournalTransitionAllowed(const SAsyncTradeRequest &first,
                                         const SAsyncTradeRequest &second)
    {
        if(!JournalIdentityMatches(first, second) ||
           (first.ticket > 0 && first.ticket != second.ticket) ||
           (first.confirmed && !second.confirmed) ||
           second.filledVolume + 1e-8 < first.filledVolume ||
           second.filledValue + 1e-8 < first.filledValue)
            return false;

        if(first.journalState == second.journalState)
            return true;
        if(first.journalState == ASYNC_JOURNAL_RESOLVED ||
           first.journalState == ASYNC_JOURNAL_FAILED)
            return false;

        if(first.journalState == ASYNC_JOURNAL_PREPARED)
            return second.journalState == ASYNC_JOURNAL_PENDING ||
                   second.journalState == ASYNC_JOURNAL_QUARANTINED ||
                   second.journalState == ASYNC_JOURNAL_FAILED ||
                   second.journalState == ASYNC_JOURNAL_RESOLVED;
        if(first.journalState == ASYNC_JOURNAL_PENDING)
            return second.journalState == ASYNC_JOURNAL_QUARANTINED ||
                   second.journalState == ASYNC_JOURNAL_FAILED ||
                   second.journalState == ASYNC_JOURNAL_RESOLVED;
        if(first.journalState == ASYNC_JOURNAL_QUARANTINED)
            return second.journalState == ASYNC_JOURNAL_RESOLVED;
        return false;
    }

    ulong ResolveMissingTicket(const SAsyncTradeRequest &request)
    {
        if(request.ticket != 0)
            return request.ticket;

        ulong excludedTickets[];
        ArrayResize(excludedTickets, 0);
        int anonymousIntentCount = 1;
        for(int i = 0; i < ArraySize(m_pendingAsyncTrades); i++)
        {
            if(m_pendingAsyncTrades[i].ticket > 0)
            {
                int size = ArraySize(excludedTickets);
                ArrayResize(excludedTickets, size + 1);
                excludedTickets[size] = m_pendingAsyncTrades[i].ticket;
            }
            else if(SameAnonymousIntent(request, m_pendingAsyncTrades[i]))
                anonymousIntentCount++;
        }
        for(int i = 0; i < ArraySize(m_quarantineTrades); i++)
        {
            if(m_quarantineTrades[i].ticket > 0)
            {
                int size = ArraySize(excludedTickets);
                ArrayResize(excludedTickets, size + 1);
                excludedTickets[size] = m_quarantineTrades[i].ticket;
            }
            else if(SameAnonymousIntent(request, m_quarantineTrades[i]))
                anonymousIntentCount++;
        }

        return FindUniqueAsyncOrderTicket(request, excludedTickets, anonymousIntentCount);
    }

    bool PersistLifecycle(SAsyncTradeRequest &asyncTrade)
    {
        asyncTrade.persistedTime = TimeCurrent();
        if(PersistAsyncTradeRequest(asyncTrade))
        {
            asyncTrade.persisted = true;
            return true;
        }

        asyncTrade.persisted = false;
        m_asyncReplayComplete = false;
        return false;
    }

    void QueueResolvedSynchronous(const SAsyncTradeRequest &resolved)
    {
        if(resolved.executionSource != ASYNC_EXEC_SYNC || !resolved.persisted ||
           resolved.journalState != ASYNC_JOURNAL_RESOLVED)
            return;
        int size = ArraySize(m_resolvedSynchronous);
        ArrayResize(m_resolvedSynchronous, size + 1);
        m_resolvedSynchronous[size] = resolved;
    }

    void ReleaseDurableTerminalOwnership(const SAsyncTradeRequest &request)
    {
        if(!request.persisted || request.reservationOwnerTag == "" ||
           (request.journalState != ASYNC_JOURNAL_RESOLVED &&
            request.journalState != ASYNC_JOURNAL_FAILED) ||
           m_executionRiskManager == NULL)
            return;
        m_executionRiskManager.ReleaseVirtualPosition(request.reservationOwnerTag);
    }

    void RetryPendingPersistence()
    {
        for(int i = ArraySize(m_pendingAsyncTrades) - 1; i >= 0; i--)
        {
            if(!m_pendingAsyncTrades[i].persisted)
                PersistLifecycle(m_pendingAsyncTrades[i]);

            if(m_pendingAsyncTrades[i].persisted &&
               (m_pendingAsyncTrades[i].journalState == ASYNC_JOURNAL_FAILED ||
                m_pendingAsyncTrades[i].journalState == ASYNC_JOURNAL_RESOLVED))
            {
                QueueResolvedSynchronous(m_pendingAsyncTrades[i]);
                ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);
                RemovePendingAt(i);
            }
        }
    }

    void RetryQuarantinePersistence()
    {
        for(int i = ArraySize(m_quarantineTrades) - 1; i >= 0; i--)
        {
            if(!m_quarantineTrades[i].persisted)
                PersistLifecycle(m_quarantineTrades[i]);

            if(m_quarantineTrades[i].persisted &&
               m_quarantineTrades[i].journalState == ASYNC_JOURNAL_RESOLVED)
            {
                QueueResolvedSynchronous(m_quarantineTrades[i]);
                ReleaseDurableTerminalOwnership(m_quarantineTrades[i]);
                RemoveQuarantineAt(i);
            }
        }
    }

public:
    CTradeMgrAsyncExecutor() : m_maxPendingAsync(10),
                               m_asyncModeEnabled(false),
                               m_asyncReplayComplete(false),
                               m_executionRiskManager(NULL),
                               m_requestSequence(0)
    {
        ArrayResize(m_pendingAsyncTrades, 0);
        ArrayResize(m_quarantineTrades, 0);
        ArrayResize(m_resolvedSynchronous, 0);
        ArrayResize(m_seenIdempotencyKeys, 0);
    }

    bool IsAsyncModeEnabled() const { return m_asyncModeEnabled; }
    void SetExecutionRiskManager(CUnifiedRiskManager* riskManager) { m_executionRiskManager = riskManager; }
    void SetAsyncModeEnabled(const bool enabled) { m_asyncModeEnabled = enabled; }
    void FreePending()
    {
        ArrayFree(m_pendingAsyncTrades);
        ArrayFree(m_quarantineTrades);
        ArrayFree(m_seenIdempotencyKeys);
    }

    int GetPendingAsyncCount() const
    {
        return ArraySize(m_pendingAsyncTrades);
    }

    int GetQuarantineCount() const
    {
        return ArraySize(m_quarantineTrades);
    }

    int GetUnresolvedAsyncRequestCount() const
    {
        return ArraySize(m_pendingAsyncTrades) + ArraySize(m_quarantineTrades);
    }

    int GetAsyncRecoverySnapshot(SAsyncTradeRequest &requests[], bool &replayComplete) const
    {
        int pendingCount = ArraySize(m_pendingAsyncTrades);
        int quarantineCount = ArraySize(m_quarantineTrades);
        int total = pendingCount + quarantineCount;
        if(ArrayResize(requests, total) != total)
        {
            replayComplete = false;
            return -1;
        }

        for(int i = 0; i < pendingCount; i++)
            requests[i] = m_pendingAsyncTrades[i];
        for(int i = 0; i < quarantineCount; i++)
            requests[pendingCount + i] = m_quarantineTrades[i];

        replayComplete = m_asyncReplayComplete;
        return total;
    }

    ulong GetPendingAsyncTicket(int index) const
    {
        if(index < 0 || index >= ArraySize(m_pendingAsyncTrades))
            return 0;
        return m_pendingAsyncTrades[index].ticket;
    }

    ulong GetQuarantineTicket(int index) const
    {
        if(index < 0 || index >= ArraySize(m_quarantineTrades))
            return 0;
        return m_quarantineTrades[index].ticket;
    }

    bool RememberIdempotencyKey(const string key)
    {
        if(key == "" || IsDuplicateIdempotencyKey(key))
            return false;

        int size = ArraySize(m_seenIdempotencyKeys);
        if(ArrayResize(m_seenIdempotencyKeys, size + 1) != size + 1)
            return false;
        m_seenIdempotencyKeys[size] = key;
        return true;
    }

    bool IsDuplicateIdempotencyKey(const string key) const
    {
        if(key == "")
            return true;
        for(int i = 0; i < ArraySize(m_seenIdempotencyKeys); i++)
        {
            if(m_seenIdempotencyKeys[i] == key)
                return true;
        }
        for(int i = 0; i < ArraySize(m_pendingAsyncTrades); i++)
        {
            if(m_pendingAsyncTrades[i].idempotencyKey == key)
                return true;
        }
        for(int i = 0; i < ArraySize(m_quarantineTrades); i++)
        {
            if(m_quarantineTrades[i].idempotencyKey == key)
                return true;
        }
        return false;
    }

    bool CheckSendGuards(const string symbol, const double lot)
    {
        if(!m_asyncReplayComplete)
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=AsyncRecoveryNotComplete", symbol);
            return false;
        }

        if(!m_asyncModeEnabled)
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=AsyncModeDisabled", symbol);
            return false;
        }

        if(symbol == "")
        {
            Print("[ASYNC-TRADE-REJECTED] reason=EmptySymbol");
            return false;
        }
        if(lot <= 0.0)
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=InvalidLot lot=%.2f", symbol, lot);
            return false;
        }

        int trackedCount = ArraySize(m_pendingAsyncTrades) + ArraySize(m_quarantineTrades);
        if(trackedCount >= m_maxPendingAsync)
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=MaxTrackedReached pending=%d quarantined=%d max=%d",
                        symbol, ArraySize(m_pendingAsyncTrades), ArraySize(m_quarantineTrades), m_maxPendingAsync);
            return false;
        }

        return true;
    }

    bool PrepareSynchronous(const ENUM_ORDER_TYPE orderType,
                            const string symbol,
                            const double lot,
                            const double executionPrice,
                            const double sl,
                            const double tp,
                            const ulong magic,
                            const string comment,
                            const string intentId,
                            const string reservationOwnerTag,
                            const double riskReservedPct,
                            string &preparedKey)
    {
        preparedKey = "";
        if(!m_asyncReplayComplete || symbol == "" || comment == "" || magic == 0 ||
           !(lot > 0.0) || !MathIsValidNumber(lot) ||
           !(executionPrice > 0.0) || !MathIsValidNumber(executionPrice) ||
           !(sl > 0.0) || !MathIsValidNumber(sl) ||
           !(tp >= 0.0) || !MathIsValidNumber(tp) ||
           !(riskReservedPct > 0.0) || !MathIsValidNumber(riskReservedPct) ||
           intentId == "" || reservationOwnerTag == "")
        {
            PrintFormat("[SYNC-TRADE-REJECTED] %s | reason=IncompleteDurableIntent", symbol);
            return false;
        }
        int trackedCount = ArraySize(m_pendingAsyncTrades) + ArraySize(m_quarantineTrades);
        if(trackedCount >= m_maxPendingAsync)
        {
            PrintFormat("[SYNC-TRADE-REJECTED] %s | reason=MaxTrackedReached", symbol);
            return false;
        }

        string key = intentId + "|" + BuildRequestId(magic);
        if(!RememberIdempotencyKey(key))
        {
            PrintFormat("[SYNC-TRADE-REJECTED] %s | reason=DuplicateIntent", symbol);
            return false;
        }

        int newSize = ArraySize(m_pendingAsyncTrades) + 1;
        if(ArrayResize(m_pendingAsyncTrades, newSize) != newSize)
            return false;
        int idx = newSize - 1;
        m_pendingAsyncTrades[idx].requestId = BuildRequestId(magic);
        m_pendingAsyncTrades[idx].riskReservedPct = riskReservedPct;
        m_pendingAsyncTrades[idx].journalState = ASYNC_JOURNAL_PREPARED;
        m_pendingAsyncTrades[idx].symbol = symbol;
        m_pendingAsyncTrades[idx].orderType = orderType;
        m_pendingAsyncTrades[idx].lot = lot;
        m_pendingAsyncTrades[idx].price = executionPrice;
        m_pendingAsyncTrades[idx].sl = sl;
        m_pendingAsyncTrades[idx].tp = tp;
        m_pendingAsyncTrades[idx].magic = magic;
        m_pendingAsyncTrades[idx].submitTime = TimeCurrent();
        m_pendingAsyncTrades[idx].comment = comment;
        m_pendingAsyncTrades[idx].idempotencyKey = key;
        m_pendingAsyncTrades[idx].executionSource = ASYNC_EXEC_SYNC;
        m_pendingAsyncTrades[idx].reservationOwnerTag = reservationOwnerTag;
        m_pendingAsyncTrades[idx].durableOwnership = true;
        if(!PersistLifecycle(m_pendingAsyncTrades[idx]))
        {
            RemovePendingAt(idx);
            PrintFormat("[SYNC-TRADE-REJECTED] %s | reason=PreparedIntentNotDurable", symbol);
            return false;
        }
        if(m_executionRiskManager == NULL ||
           !m_executionRiskManager.MarkVirtualPositionDurable(reservationOwnerTag))
        {
            m_pendingAsyncTrades[idx].journalState = ASYNC_JOURNAL_FAILED;
            m_pendingAsyncTrades[idx].expired = true;
            if(PersistLifecycle(m_pendingAsyncTrades[idx]))
            {
                ReleaseDefiniteSynchronousFailure(reservationOwnerTag);
                RemovePendingAt(idx);
            }
            PrintFormat("[SYNC-TRADE-REJECTED] %s | reason=ReservationOwnerNotDurable", symbol);
            return false;
        }
        preparedKey = key;
        return true;
    }

    bool MarkSubmissionUncertain(const string preparedKey)
    {
        for(int i = ArraySize(m_pendingAsyncTrades) - 1; i >= 0; i--)
        {
            if(m_pendingAsyncTrades[i].idempotencyKey != preparedKey ||
               m_pendingAsyncTrades[i].executionSource != ASYNC_EXEC_SYNC)
                continue;
            m_pendingAsyncTrades[i].journalState = m_pendingAsyncTrades[i].ticket > 0
                                                   ? ASYNC_JOURNAL_PENDING
                                                   : ASYNC_JOURNAL_PREPARED;
            return PersistLifecycle(m_pendingAsyncTrades[i]);
        }
        return false;
    }

    bool MarkSubmissionResult(const string preparedKey, const MqlTradeResult &result,
                              bool &definiteFailure)
    {
        definiteFailure = false;
        for(int i = ArraySize(m_pendingAsyncTrades) - 1; i >= 0; i--)
        {
            if(m_pendingAsyncTrades[i].idempotencyKey != preparedKey || m_pendingAsyncTrades[i].executionSource != ASYNC_EXEC_SYNC)
                continue;
            m_pendingAsyncTrades[i].ticket = result.order;
            m_pendingAsyncTrades[i].executionReceipt.orderTicket = result.order;
            m_pendingAsyncTrades[i].executionReceipt.dealTicket = result.deal;
            m_pendingAsyncTrades[i].executionReceipt.retcode = result.retcode;
            m_pendingAsyncTrades[i].executionReceipt.averagePrice = result.price;
            m_pendingAsyncTrades[i].executionReceipt.filledVolume = result.volume;
            bool uncertain = result.volume > 0.0 || result.order > 0 || result.retcode == 0 ||
                             result.retcode == TRADE_RETCODE_PLACED ||
                             result.retcode == TRADE_RETCODE_DONE ||
                             result.retcode == TRADE_RETCODE_DONE_PARTIAL ||
                             result.retcode == TRADE_RETCODE_TIMEOUT ||
                             result.retcode == TRADE_RETCODE_CONNECTION;
            if(!uncertain)
            {
                m_pendingAsyncTrades[i].journalState = ASYNC_JOURNAL_FAILED;
                m_pendingAsyncTrades[i].expired = true;
            }
            else
                m_pendingAsyncTrades[i].journalState = m_pendingAsyncTrades[i].ticket > 0 ? ASYNC_JOURNAL_PENDING : ASYNC_JOURNAL_PREPARED;
            bool durable = PersistLifecycle(m_pendingAsyncTrades[i]);
            if(durable && m_pendingAsyncTrades[i].journalState == ASYNC_JOURNAL_FAILED)
            {
                definiteFailure = true;
                RemovePendingAt(i);
            }
            return durable;
        }
        return false;
    }

    void ReleaseDefiniteSynchronousFailure(const string reservationOwnerTag)
    {
        if(reservationOwnerTag == "" || m_executionRiskManager == NULL)
            return;
        m_executionRiskManager.ReleaseVirtualPosition(reservationOwnerTag);
    }

    bool HasAsyncReservationOwner(const string ownerTag) const
    {
        if(ownerTag == "")
            return false;
        for(int i = 0; i < ArraySize(m_pendingAsyncTrades); i++)
        {
            if(m_pendingAsyncTrades[i].reservationOwnerTag == ownerTag)
                return true;
        }
        for(int i = 0; i < ArraySize(m_quarantineTrades); i++)
        {
            if(m_quarantineTrades[i].reservationOwnerTag == ownerTag)
                return true;
        }
        return false;
    }

    bool GetSynchronousBrokerReceipt(const string preparedKey, STradeExecutionReceipt &receipt)
    {
        SAsyncTradeRequest intent;
        bool found = false;
        for(int i = ArraySize(m_pendingAsyncTrades) - 1; i >= 0; i--)
        {
            if(m_pendingAsyncTrades[i].idempotencyKey == preparedKey &&
               m_pendingAsyncTrades[i].executionSource == ASYNC_EXEC_SYNC)
            {
                intent = m_pendingAsyncTrades[i];
                found = true;
                break;
            }
        }
        if(!found)
        {
            for(int i = ArraySize(m_resolvedSynchronous) - 1; i >= 0; i--)
            {
                if(m_resolvedSynchronous[i].idempotencyKey == preparedKey)
                {
                    intent = m_resolvedSynchronous[i];
                    found = true;
                    break;
                }
            }
        }
        if(!found || intent.ticket == 0)
            return false;

        if(intent.filledVolume <= 0.0)
        {
            datetime historyFrom = (intent.submitTime > 3600) ? intent.submitTime - 3600 : 0;
            if(!HistorySelect(historyFrom, TimeCurrent() + 3600) || !HistoryOrderSelect(intent.ticket))
                return false;
            if((ulong)HistoryOrderGetInteger(intent.ticket, ORDER_MAGIC) != intent.magic ||
               HistoryOrderGetString(intent.ticket, ORDER_SYMBOL) != intent.symbol ||
               (ENUM_ORDER_TYPE)HistoryOrderGetInteger(intent.ticket, ORDER_TYPE) != intent.orderType)
                return false;

            ulong dealTicket = 0;
            if(!FillVolumeFromDeals(intent.ticket, intent.symbol, intent.magic,
                                    intent.filledVolume, intent.filledValue, dealTicket))
                return false;
            intent.executionReceipt.orderTicket = intent.ticket;
            intent.executionReceipt.dealTicket = dealTicket;
            intent.executionReceipt.filledVolume = intent.filledVolume;
            intent.executionReceipt.averagePrice = intent.filledValue / intent.filledVolume;
            if(!intent.confirmed && !PersistLifecycle(intent))
                return false;
        }
        if(intent.filledVolume <= 0.0 || intent.filledValue <= 0.0)
            return false;

        receipt = STradeExecutionReceipt();
        receipt.accepted = true;
        receipt.orderTicket = intent.ticket;
        receipt.dealTicket = intent.executionReceipt.dealTicket;
        receipt.retcode = intent.executionReceipt.retcode;
        receipt.retryCount = intent.retryCount;
        receipt.requestedVolume = intent.lot;
        receipt.filledVolume = intent.filledVolume;
        receipt.requestedPrice = intent.price;
        receipt.averagePrice = intent.filledValue / intent.filledVolume;
        receipt.partialFill = intent.filledVolume + 1e-8 < intent.lot;
        receipt.stopLoss = intent.sl;
        receipt.takeProfit = intent.tp;
        receipt.symbol = intent.symbol;
        receipt.submitTime = intent.submitTime;
        receipt.note = "sync_broker_deals";
        if(intent.submitTime > 0)
            receipt.roundTripMs = (ulong)(TimeCurrent() - intent.submitTime) * 1000;
        return true;
    }

    int ConsumeResolvedSynchronous(SAsyncTradeRequest &resolved[])
    {
        int count = ArraySize(m_resolvedSynchronous);
        if(ArrayResize(resolved, count) != count)
            return -1;
        for(int i = 0; i < count; i++)
            resolved[i] = m_resolvedSynchronous[i];
        ArrayResize(m_resolvedSynchronous, 0);
        return count;
    }

// Build + submit the async request and record it as pending
    bool SubmitAsync(const ENUM_ORDER_TYPE orderType,
                     const string symbol,
                     const double normalizedLot,
                     const double executionPrice,
                     const double sl,
                     const double tp,
                     const ulong magic,
                     const int timeoutMs,
                     const uint slippage,
                     const ENUM_ORDER_TYPE_FILLING orderFillMode,
                     const double riskReservedPct,
                     const string idempotencyKey,
                     bool &submissionAttempted)
    {
        submissionAttempted = false;
        if(!(riskReservedPct > 0.0) || !MathIsValidNumber(riskReservedPct))
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=MissingOrInvalidRiskReservation riskPct=%.17g",
                        symbol, riskReservedPct);
            return false;
        }
        if(idempotencyKey == "")
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=MissingIdempotencyKey", symbol);
            return false;
        }
        if(IsDuplicateIdempotencyKey(idempotencyKey))
        {
            PrintFormat("[ASYNC-TRADE-DUPLICATE] %s | key=%s - send suppressed", symbol, idempotencyKey);
            return false;
        }
        if(!RememberIdempotencyKey(idempotencyKey))
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=IdempotencyKeyNotTracked", symbol);
            return false;
        }

        string requestId = BuildRequestId(magic);

        MqlTradeRequest request = {};
        request.action    = TRADE_ACTION_DEAL;
        request.symbol    = symbol;
        request.volume    = normalizedLot;
        request.type      = orderType;
        request.price     = executionPrice;
        request.sl        = sl;
        request.tp        = tp;
        request.magic     = magic;
        request.comment   = BuildAsyncBrokerLineage(idempotencyKey);
        if(request.comment == "")
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=BrokerLineageUnavailable", symbol);
            return false;
        }
        request.deviation = slippage;
        request.type_filling = orderFillMode;

        int newSize = ArraySize(m_pendingAsyncTrades) + 1;
        if(ArrayResize(m_pendingAsyncTrades, newSize) != newSize)
        {
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=PendingTrackingAllocationFailed", symbol);
            return false;
        }
        int idx = newSize - 1;
        m_pendingAsyncTrades[idx].requestId = requestId;
        m_pendingAsyncTrades[idx].riskReservedPct = riskReservedPct;
        m_pendingAsyncTrades[idx].journalState = ASYNC_JOURNAL_PREPARED;
        m_pendingAsyncTrades[idx].ticket = 0;
        m_pendingAsyncTrades[idx].symbol = symbol;
        m_pendingAsyncTrades[idx].orderType = orderType;
        m_pendingAsyncTrades[idx].lot = normalizedLot;
        m_pendingAsyncTrades[idx].price = executionPrice;
        m_pendingAsyncTrades[idx].sl = sl;
        m_pendingAsyncTrades[idx].tp = tp;
        m_pendingAsyncTrades[idx].magic = magic;
        m_pendingAsyncTrades[idx].submitTime = TimeCurrent();
        m_pendingAsyncTrades[idx].timeoutMs = timeoutMs;
        m_pendingAsyncTrades[idx].confirmed = false;
        m_pendingAsyncTrades[idx].expired = false;
        m_pendingAsyncTrades[idx].comment = request.comment;
        m_pendingAsyncTrades[idx].idempotencyKey = idempotencyKey;
        m_pendingAsyncTrades[idx].retryCount = 0;
        m_pendingAsyncTrades[idx].persisted = false;
        m_pendingAsyncTrades[idx].persistedTime = 0;
        m_pendingAsyncTrades[idx].filledVolume = 0.0;
        m_pendingAsyncTrades[idx].filledValue = 0.0;
        m_pendingAsyncTrades[idx].executionSource = ASYNC_EXEC_ASYNC;
        m_pendingAsyncTrades[idx].reservationOwnerTag = idempotencyKey;
        m_pendingAsyncTrades[idx].durableOwnership = true;

        if(!PersistAsyncTradeRequest(m_pendingAsyncTrades[idx]))
        {
            RemovePendingAt(idx);
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=PreparedRiskReservationNotDurable", symbol);
            return false;
        }
        m_pendingAsyncTrades[idx].persisted = true;
        if(m_executionRiskManager == NULL ||
           !m_executionRiskManager.MarkVirtualPositionDurable(idempotencyKey))
        {
            m_pendingAsyncTrades[idx].journalState = ASYNC_JOURNAL_FAILED;
            m_pendingAsyncTrades[idx].expired = true;
            if(!PersistLifecycle(m_pendingAsyncTrades[idx]))
                PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | failed-send tombstone not durable; record retained",
                            m_pendingAsyncTrades[idx].requestId);
            else
            {
                ReleaseDefiniteSynchronousFailure(idempotencyKey);
                RemovePendingAt(idx);
            }
            PrintFormat("[ASYNC-TRADE-REJECTED] %s | reason=ReservationOwnerNotDurable", symbol);
            return false;
        }

        submissionAttempted = true;
        MqlTradeResult result = {};
        bool sent = OrderSendAsync(request, result);
        bool submissionAccepted =
            result.retcode == TRADE_RETCODE_PLACED ||
            result.retcode == TRADE_RETCODE_DONE ||
            result.retcode == TRADE_RETCODE_DONE_PARTIAL;
        bool submissionUncertain =
            result.order > 0 ||
            result.retcode == TRADE_RETCODE_TIMEOUT ||
            result.retcode == TRADE_RETCODE_CONNECTION ||
            (sent && result.retcode == 0);

        if(!submissionAccepted && !submissionUncertain)
        {
            PrintFormat("[ASYNC-TRADE-FAILED] %s | retcode=%u | comment=%s | err=%d",
                        symbol, result.retcode, result.comment, GetLastError());
            m_pendingAsyncTrades[idx].journalState = ASYNC_JOURNAL_FAILED;
            m_pendingAsyncTrades[idx].expired = true;
            if(!PersistLifecycle(m_pendingAsyncTrades[idx]))
            {
                PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | failed-send tombstone not durable; record retained for retry",
                            m_pendingAsyncTrades[idx].requestId);
            }
            else
            {
                ReleaseDefiniteSynchronousFailure(idempotencyKey);
                RemovePendingAt(idx);
            }
            return false;
        }

        m_pendingAsyncTrades[idx].ticket      = result.order;
        m_pendingAsyncTrades[idx].journalState = result.order > 0
                                                 ? ASYNC_JOURNAL_PENDING
                                                 : ASYNC_JOURNAL_PREPARED;
        if(!PersistLifecycle(m_pendingAsyncTrades[idx]))
        {
            PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s ticket=%I64u | submission state not durable; record retained for reconciliation",
                        m_pendingAsyncTrades[idx].requestId, result.order);
        }

        PrintFormat("[ASYNC-TRADE-SENT] Symbol=%s Type=%s Lot=%.2f Price=%.5f Ticket=%I64u Key=%s",
                    symbol, EnumToString(orderType), normalizedLot, executionPrice, result.order, idempotencyKey);

        return true;
    }

// Process trade transaction event (call from OnTradeTransaction)
    void ProcessTradeTransaction(const MqlTradeTransaction &trans,
                                 const MqlTradeRequest &request,
                                 const MqlTradeResult &result,
                                 CExecutionQualityTracker &execQuality)
    {
        if(trans.type != TRADE_TRANSACTION_DEAL_ADD)
            return;

        if(trans.deal == 0 || !HistoryDealSelect(trans.deal) ||
           !MathIsValidNumber(trans.volume) || trans.volume <= 0.0 ||
           !MathIsValidNumber(trans.price) || trans.price <= 0.0)
            return;

        ulong dealOrder = (ulong)HistoryDealGetInteger(trans.deal, DEAL_ORDER);
        ENUM_DEAL_ENTRY dealEntry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY);
        ulong dealMagic = (ulong)HistoryDealGetInteger(trans.deal, DEAL_MAGIC);
        string dealSymbol = HistoryDealGetString(trans.deal, DEAL_SYMBOL);
        if(dealOrder != trans.order || dealSymbol == "" ||
           (dealEntry != DEAL_ENTRY_IN && dealEntry != DEAL_ENTRY_INOUT))
            return;

        int pendingCount = ArraySize(m_pendingAsyncTrades);
        if(pendingCount == 0)
            return;

        // Matched by ORDER ticket: SubmitAsync stored result.order, trans.order carries it.
        for(int i = pendingCount - 1; i >= 0; i--)
        {
            if(m_pendingAsyncTrades[i].ticket == dealOrder &&
               m_pendingAsyncTrades[i].magic == dealMagic &&
               m_pendingAsyncTrades[i].symbol == dealSymbol &&
               !m_pendingAsyncTrades[i].confirmed)
            {
                datetime historyFrom = (m_pendingAsyncTrades[i].submitTime > 3600)
                                       ? m_pendingAsyncTrades[i].submitTime - 3600 : 0;
                if(!HistorySelect(historyFrom, TimeCurrent() + 3600))
                    break;
                double historyFilled = 0.0;
                double historyValue = 0.0;
                ulong historyDealTicket = 0;
                if(!FillVolumeFromDeals(dealOrder, dealSymbol, dealMagic,
                                        historyFilled, historyValue, historyDealTicket))
                    break;
                m_pendingAsyncTrades[i].filledVolume = historyFilled;
                m_pendingAsyncTrades[i].filledValue = historyValue;
                if(m_pendingAsyncTrades[i].executionReceipt.dealTicket == 0)
                    m_pendingAsyncTrades[i].executionReceipt.dealTicket = historyDealTicket;

                double filled = m_pendingAsyncTrades[i].filledVolume;
                double requested = m_pendingAsyncTrades[i].lot;
                if(filled + 1e-8 < requested)
                {
                    if(!PersistLifecycle(m_pendingAsyncTrades[i]))
                    {
                        PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | partial fill update not durable",
                                    m_pendingAsyncTrades[i].requestId);
                    }
                    PrintFormat("[ASYNC-TRADE-PARTIAL] Ticket=%I64u filled=%.4f of %.4f - awaiting remainder or timeout",
                                m_pendingAsyncTrades[i].ticket, filled, requested);
                    break;
                }

                m_pendingAsyncTrades[i].confirmed = true;
                m_pendingAsyncTrades[i].journalState = ASYNC_JOURNAL_RESOLVED;
                m_pendingAsyncTrades[i].executionReceipt.filledVolume = filled;
                m_pendingAsyncTrades[i].executionReceipt.averagePrice = m_pendingAsyncTrades[i].filledValue / filled;
                bool tombstoneDurable = PersistLifecycle(m_pendingAsyncTrades[i]);
                if(!tombstoneDurable)
                {
                    PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | resolved fill tombstone not durable",
                                m_pendingAsyncTrades[i].requestId);
                    break;
                }
                double averagePrice = m_pendingAsyncTrades[i].filledValue / filled;

                double pointSize = SymbolInfoDouble(m_pendingAsyncTrades[i].symbol, SYMBOL_POINT);
                // Point size is the slippage divisor: clamp it so bad symbol data cannot give NaN.
                if(pointSize <= 1e-15) pointSize = 1e-15;
                double slippage = 0.0;
                if(pointSize > 0.0 && averagePrice > 0.0 && m_pendingAsyncTrades[i].price > 0.0)
                    slippage = MathAbs(averagePrice - m_pendingAsyncTrades[i].price) / pointSize;

                PrintFormat("[ASYNC-TRADE-CONFIRMED] Ticket=%I64u Price=%.5f (expected=%.5f slippage=%.1f pts)",
                            m_pendingAsyncTrades[i].ticket,
                            averagePrice,
                            m_pendingAsyncTrades[i].price,
                            slippage);

                STradeExecutionReceipt receipt;
                receipt.accepted        = true;
                receipt.orderTicket     = m_pendingAsyncTrades[i].ticket;
                receipt.requestedVolume = requested;
                receipt.filledVolume    = filled;
                receipt.requestedPrice  = m_pendingAsyncTrades[i].price;
                receipt.averagePrice    = averagePrice;
                receipt.slippagePoints  = slippage;
                receipt.stopLoss        = m_pendingAsyncTrades[i].sl;
                receipt.takeProfit      = m_pendingAsyncTrades[i].tp;
                receipt.symbol          = m_pendingAsyncTrades[i].symbol;
                receipt.submitTime      = m_pendingAsyncTrades[i].submitTime;
                receipt.note            = m_pendingAsyncTrades[i].expired ? "async_late_fill" : "async_confirmed";
                if(m_pendingAsyncTrades[i].submitTime > 0)
                {
                    ulong elapsedMs = (ulong)(TimeCurrent() - m_pendingAsyncTrades[i].submitTime) * 1000;
                    receipt.roundTripMs = elapsedMs;
                }
                execQuality.UpdateExecutionMetrics(receipt);
                if(tombstoneDurable)
                {
                    QueueResolvedSynchronous(m_pendingAsyncTrades[i]);
                    ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);
                    RemovePendingAt(i);
                }

                break;
            }
        }
    }

// Check for timed-out async trades (call from OnTimer)
    void CheckAsyncTimeouts(CExecutionQualityTracker &execQuality)
    {
        RetryPendingPersistence();
        RetryQuarantinePersistence();
        datetime checkTime = TimeCurrent();

        for(int i = ArraySize(m_pendingAsyncTrades) - 1; i >= 0; i--)
        {
            if(m_pendingAsyncTrades[i].confirmed)
                continue;

            if(m_pendingAsyncTrades[i].executionSource != ASYNC_EXEC_ASYNC)
            {
                if(SettleExpiredRequest(i, execQuality))
                    RemovePendingAt(i);
                continue;
            }

            if(!m_pendingAsyncTrades[i].expired)
            {
                long elapsedMs = (long)(checkTime - m_pendingAsyncTrades[i].submitTime) * 1000;
                if(elapsedMs <= m_pendingAsyncTrades[i].timeoutMs)
                    continue;

                m_pendingAsyncTrades[i].expired = true;
                PrintFormat("[ASYNC-TRADE-TIMEOUT] Ticket=%I64u expired after %I64dms (limit=%dms) - reconciling with broker",
                            m_pendingAsyncTrades[i].ticket,
                            elapsedMs,
                            m_pendingAsyncTrades[i].timeoutMs);
            }

            if(SettleExpiredRequest(i, execQuality))
                RemovePendingAt(i);
        }

        // Re-check quarantined orders against broker history every timer tick so a late
        // fill is still reconciled instead of escaping tracking.
        CheckQuarantineReconciliation(execQuality);
    }

    // Re-check quarantined orders against broker history on each timer tick.
    // An order stays in quarantine until the broker shows a deal for it; only then is it
    // reconciled and removed, so a later fill can never escape reconciliation.
    void CheckQuarantineReconciliation(CExecutionQualityTracker &execQuality)
    {
        if(ArraySize(m_quarantineTrades) == 0)
            return;

        for(int i = ArraySize(m_quarantineTrades) - 1; i >= 0; i--)
        {
            ulong ticket = m_quarantineTrades[i].ticket;
            if(ticket == 0)
            {
                ticket = ResolveMissingTicket(m_quarantineTrades[i]);
                if(ticket == 0)
                    continue;
                m_quarantineTrades[i].ticket = ticket;
                if(!PersistLifecycle(m_quarantineTrades[i]))
                    continue;
            }
            string symbol = m_quarantineTrades[i].symbol;
            datetime submitTime = m_quarantineTrades[i].submitTime;
            datetime historyFrom = (submitTime > 3600) ? submitTime - 3600 : 0;
            if(!HistorySelect(historyFrom, TimeCurrent() + 3600))
                continue;

            double filledVolume = 0.0;
            double filledValue  = 0.0;
            ulong historyDealTicket = 0;
            bool historyHasFill = FillVolumeFromDeals(ticket, symbol, m_quarantineTrades[i].magic,
                                                      filledVolume, filledValue, historyDealTicket);

            if(!HistoryOrderSelect(ticket))
                continue;
            if((ulong)HistoryOrderGetInteger(ticket, ORDER_MAGIC) != m_quarantineTrades[i].magic ||
               HistoryOrderGetString(ticket, ORDER_SYMBOL) != symbol)
                continue;

            ENUM_ORDER_STATE orderState = (ENUM_ORDER_STATE)HistoryOrderGetInteger(ticket, ORDER_STATE);
            if(!IsTerminalOrderState(orderState))
                continue;

            m_quarantineTrades[i].filledVolume = filledVolume;
            m_quarantineTrades[i].filledValue  = filledValue;
            if(historyDealTicket > 0)
                m_quarantineTrades[i].executionReceipt.dealTicket = historyDealTicket;
            m_quarantineTrades[i].journalState = ASYNC_JOURNAL_RESOLVED;
            m_quarantineTrades[i].confirmed = true;
            m_quarantineTrades[i].expired = !historyHasFill;
            m_quarantineTrades[i].persistedTime = TimeCurrent();
            bool tombstoneDurable = PersistLifecycle(m_quarantineTrades[i]);
            if(!tombstoneDurable)
            {
                PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | quarantine resolution not durable; reservation retained",
                            m_quarantineTrades[i].requestId);
            }
            double averagePrice = filledVolume > 0.0 ? filledValue / filledVolume : 0.0;

            PrintFormat("[ASYNC-TRADE-RECONCILED] Ticket=%I64u | %s | terminal fill volume=%.4f of %.4f | avgPrice=%.5f",
                        ticket, symbol, filledVolume, m_quarantineTrades[i].lot, averagePrice);

            STradeExecutionReceipt receipt;
            receipt.accepted        = (filledVolume > 0.0);
            receipt.orderTicket     = ticket;
            receipt.dealTicket      = historyDealTicket;
            receipt.requestedVolume = m_quarantineTrades[i].lot;
            receipt.filledVolume    = filledVolume;
            receipt.averagePrice    = averagePrice;
            receipt.requestedPrice  = m_quarantineTrades[i].price;
            receipt.stopLoss        = m_quarantineTrades[i].sl;
            receipt.takeProfit      = m_quarantineTrades[i].tp;
            receipt.symbol          = symbol;
            receipt.submitTime      = m_quarantineTrades[i].submitTime;
            receipt.note            = (filledVolume > 0.0) ? "async_quarantine_reconciled" : "async_quarantine_zero_fill";
            if(m_quarantineTrades[i].submitTime > 0)
                receipt.roundTripMs = (ulong)(TimeCurrent() - m_quarantineTrades[i].submitTime) * 1000;
            execQuality.UpdateExecutionMetrics(receipt);

            if(tombstoneDurable)
            {
                QueueResolvedSynchronous(m_quarantineTrades[i]);
                ReleaseDurableTerminalOwnership(m_quarantineTrades[i]);
                RemoveQuarantineAt(i);
            }
        }
    }

    static bool IsTerminalOrderState(const ENUM_ORDER_STATE state)
    {
        return (state == ORDER_STATE_CANCELED || state == ORDER_STATE_FILLED ||
                state == ORDER_STATE_REJECTED || state == ORDER_STATE_EXPIRED);
    }

    void RemoveQuarantineAt(const int index)
    {
        for(int j = index; j < ArraySize(m_quarantineTrades) - 1; j++)
            m_quarantineTrades[j] = m_quarantineTrades[j + 1];
        ArrayResize(m_quarantineTrades, ArraySize(m_quarantineTrades) - 1);
    }

    // Sum broker entry-deal volume and value for one exact order identity.
    bool FillVolumeFromDeals(const ulong ticket, const string symbol, const ulong magic,
                             double &filledVolume, double &filledValue, ulong &dealTicket)
    {
        filledVolume = 0.0;
        filledValue  = 0.0;
        dealTicket = 0;
        int total = HistoryDealsTotal();
        for(int d = 0; d < total; d++)
        {
            ulong candidateDealTicket = HistoryDealGetTicket(d);
            if(candidateDealTicket == 0)
                continue;
            long dealOrder = HistoryDealGetInteger(candidateDealTicket, DEAL_ORDER);
            if((ulong)dealOrder != ticket)
                continue;
            string dealSymbol = HistoryDealGetString(candidateDealTicket, DEAL_SYMBOL);
            if(dealSymbol != symbol || (ulong)HistoryDealGetInteger(candidateDealTicket, DEAL_MAGIC) != magic)
                continue;
            ENUM_DEAL_ENTRY entry = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(candidateDealTicket, DEAL_ENTRY);
            if(entry != DEAL_ENTRY_IN && entry != DEAL_ENTRY_INOUT)
                continue;

            double dealVol  = HistoryDealGetDouble(candidateDealTicket, DEAL_VOLUME);
            double dealPrice= HistoryDealGetDouble(candidateDealTicket, DEAL_PRICE);
            if(dealVol <= 0.0 || dealPrice <= 0.0)
                continue;
            if(dealTicket == 0)
                dealTicket = candidateDealTicket;
            filledVolume   += dealVol;
            filledValue    += dealPrice * dealVol;
        }
        return filledVolume > 0.0;
    }

    // Returns true once the broker reports a final order state and the receipt has been emitted,
    // or the order has been moved to quarantine (removed from pending either way).
    bool SettleExpiredRequest(const int i, CExecutionQualityTracker &execQuality)
    {
        ulong ticket = m_pendingAsyncTrades[i].ticket;
        if(ticket == 0)
        {
            ticket = ResolveMissingTicket(m_pendingAsyncTrades[i]);
            if(ticket == 0)
                return false;
            m_pendingAsyncTrades[i].ticket = ticket;
            m_pendingAsyncTrades[i].journalState = ASYNC_JOURNAL_PENDING;
            if(!PersistLifecycle(m_pendingAsyncTrades[i]))
                return false;
        }
        m_pendingAsyncTrades[i].retryCount++;
        datetime submitTime = m_pendingAsyncTrades[i].submitTime;
        datetime historyFrom = (submitTime > 3600) ? submitTime - 3600 : 0;
        if(!HistorySelect(historyFrom, TimeCurrent() + 3600))
            return false;

        // Order still live on the broker: cancel the remainder, then re-test.
        // Market-order synchronous intents are never cancelled; only broker history can settle them.
        if(m_pendingAsyncTrades[i].executionSource == ASYNC_EXEC_ASYNC &&
           ticket > 0 && OrderSelect(ticket))
        {
            if((ulong)OrderGetInteger(ORDER_MAGIC) != m_pendingAsyncTrades[i].magic ||
               OrderGetString(ORDER_SYMBOL) != m_pendingAsyncTrades[i].symbol)
            {
                PrintFormat("[ASYNC-TRADE-RECONCILE] Refusing to cancel foreign/mismatched order %I64u",
                            ticket);
                return false;
            }
            CancelOrderRemainder(m_pendingAsyncTrades[i]);
            if(OrderSelect(ticket))
                return false;   // still live, keep waiting for a fill
        }

        bool inHistory = HistoryOrderSelect(ticket);

        // Not in history yet and still within the retry budget: keep pending, re-check next tick.
        if(!inHistory && m_pendingAsyncTrades[i].retryCount < ASYNC_RECONCILE_MAX_ATTEMPTS)
            return false;

        if(inHistory)
        {
            if((ulong)HistoryOrderGetInteger(ticket, ORDER_MAGIC) != m_pendingAsyncTrades[i].magic ||
               HistoryOrderGetString(ticket, ORDER_SYMBOL) != m_pendingAsyncTrades[i].symbol)
                return false;
            ENUM_ORDER_STATE orderState = (ENUM_ORDER_STATE)HistoryOrderGetInteger(ticket, ORDER_STATE);
            if(!IsTerminalOrderState(orderState))
                return false;
        }

        // Resolve fill volume and average price from broker deals filtered by DEAL_ORDER,
        // not from order-level volumes (a partial fill need not move ORDER_VOLUME_CURRENT).
        double historyFilled = 0.0;
        double historyValue  = 0.0;
        ulong historyDealTicket = 0;
        if(inHistory)
            FillVolumeFromDeals(ticket, m_pendingAsyncTrades[i].symbol, m_pendingAsyncTrades[i].magic,
                                historyFilled, historyValue, historyDealTicket);

        double filled = historyFilled;
        double filledValue = historyValue;

        bool unreconciled = !inHistory && m_pendingAsyncTrades[i].retryCount >= ASYNC_RECONCILE_MAX_ATTEMPTS;

        if(unreconciled)
        {
            // Do not drop the order: a later fill must still be reconcilable.
            // Move it to quarantine; the timer re-checks quarantine each tick until the broker shows a final state.
            int newSize = ArraySize(m_quarantineTrades) + 1;
            if(ArrayResize(m_quarantineTrades, newSize) != newSize)
            {
                PrintFormat("[ASYNC-TRADE-QUARANTINE-FAILED] Ticket=%I64u | %s | tracking capacity unavailable; pending record retained",
                            ticket, m_pendingAsyncTrades[i].symbol);
                return false;
            }
            int qidx = newSize - 1;
            m_quarantineTrades[qidx] = m_pendingAsyncTrades[i];
            m_quarantineTrades[qidx].filledVolume = filled;
            m_quarantineTrades[qidx].filledValue  = filledValue;
            m_quarantineTrades[qidx].journalState = ASYNC_JOURNAL_QUARANTINED;
            if(!PersistLifecycle(m_quarantineTrades[qidx]))
            {
                PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | quarantine transition not durable; reservation remains unresolved",
                            m_quarantineTrades[qidx].requestId);
            }
            PrintFormat("[ASYNC-TRADE-QUARANTINED] Ticket=%I64u | %s | no broker history after %d checks - awaiting broker final state",
                        ticket, m_pendingAsyncTrades[i].symbol, m_pendingAsyncTrades[i].retryCount);
            return true;   // removed from pending; lifecycle continues in quarantine
        }

        m_pendingAsyncTrades[i].filledVolume = filled;
        m_pendingAsyncTrades[i].filledValue = filledValue;
        if(historyDealTicket > 0)
            m_pendingAsyncTrades[i].executionReceipt.dealTicket = historyDealTicket;
        m_pendingAsyncTrades[i].journalState = ASYNC_JOURNAL_RESOLVED;
        m_pendingAsyncTrades[i].confirmed = true;
        m_pendingAsyncTrades[i].expired = (filled <= 0.0);
        bool tombstoneDurable = PersistLifecycle(m_pendingAsyncTrades[i]);
        if(!tombstoneDurable)
        {
            PrintFormat("[ASYNC-TRADE-JOURNAL-CRITICAL] request=%s | timeout resolution not durable; reservation retained",
                        m_pendingAsyncTrades[i].requestId);
        }

        if(inHistory)
        {
            PrintFormat("[ASYNC-TRADE-RECONCILED] Ticket=%I64u | %s | filled=%.4f of %.4f | avgPrice=%.5f",
                        ticket, m_pendingAsyncTrades[i].symbol, filled, m_pendingAsyncTrades[i].lot,
                        filled > 0.0 ? filledValue / filled : 0.0);
        }

        STradeExecutionReceipt receipt;
        receipt.accepted        = filled > 0.0;
        receipt.orderTicket     = ticket;
        receipt.requestedVolume = m_pendingAsyncTrades[i].lot;
        receipt.filledVolume    = filled;
        receipt.averagePrice    = filled > 0.0 ? filledValue / filled : 0.0;
        receipt.requestedPrice  = m_pendingAsyncTrades[i].price;
        receipt.stopLoss        = m_pendingAsyncTrades[i].sl;
        receipt.takeProfit      = m_pendingAsyncTrades[i].tp;
        receipt.symbol          = m_pendingAsyncTrades[i].symbol;
        receipt.submitTime      = m_pendingAsyncTrades[i].submitTime;
        receipt.note            = filled > 0.0 ? "async_partial_timeout" : "async_timeout";
        if(m_pendingAsyncTrades[i].submitTime > 0)
            receipt.roundTripMs = (ulong)(TimeCurrent() - m_pendingAsyncTrades[i].submitTime) * 1000;
        execQuality.UpdateExecutionMetrics(receipt);
        if(tombstoneDurable)
        {
            QueueResolvedSynchronous(m_pendingAsyncTrades[i]);
            ReleaseDurableTerminalOwnership(m_pendingAsyncTrades[i]);
        }
        return tombstoneDurable;
    }

    static void CancelOrderRemainder(const SAsyncTradeRequest &asyncTrade)
    {
        if(asyncTrade.ticket == 0 || !OrderSelect(asyncTrade.ticket))
            return;
        if((ulong)OrderGetInteger(ORDER_MAGIC) != asyncTrade.magic ||
           OrderGetString(ORDER_SYMBOL) != asyncTrade.symbol)
        {
            PrintFormat("[ASYNC-TRADE-CANCEL] Refusing foreign/mismatched order %I64u", asyncTrade.ticket);
            return;
        }

        MqlTradeRequest request = {};
        MqlTradeResult result = {};
        request.action = TRADE_ACTION_REMOVE;
        request.order = asyncTrade.ticket;
        request.symbol = asyncTrade.symbol;
        request.magic = asyncTrade.magic;
        if(!OrderSend(request, result) || result.retcode != TRADE_RETCODE_DONE)
            PrintFormat("[ASYNC-TRADE-CANCEL] Ticket=%I64u remainder cancel retcode=%u comment=%s",
                        asyncTrade.ticket, result.retcode, result.comment);
    }

    void RemovePendingAt(const int index)
    {
        for(int j = index; j < ArraySize(m_pendingAsyncTrades) - 1; j++)
            m_pendingAsyncTrades[j] = m_pendingAsyncTrades[j + 1];
        ArrayResize(m_pendingAsyncTrades, ArraySize(m_pendingAsyncTrades) - 1);
    }

// Append one immutable reservation or lifecycle event for replay on restart.
    static bool IsCsvSafe(const string value)
    {
        return StringFind(value, ",") < 0 && StringFind(value, "\r") < 0 && StringFind(value, "\n") < 0;
    }

    static bool IsNumericField(const string value)
    {
        int length = StringLen(value);
        if(length == 0)
            return false;
        int i = 0;
        ushort ch = StringGetCharacter(value, i);
        if(ch == '-' || ch == '+')
            i++;

        bool hasDigits = false;
        while(i < length)
        {
            ch = StringGetCharacter(value, i);
            if(ch < '0' || ch > '9')
                break;
            hasDigits = true;
            i++;
        }
        if(i < length && StringGetCharacter(value, i) == '.')
        {
            i++;
            while(i < length)
            {
                ch = StringGetCharacter(value, i);
                if(ch < '0' || ch > '9')
                    break;
                hasDigits = true;
                i++;
            }
        }
        if(i == length)
            return hasDigits;
        ch = StringGetCharacter(value, i);
        if(ch != 'e' && ch != 'E')
            return false;
        i++;
        if(i < length)
        {
            ch = StringGetCharacter(value, i);
            if(ch == '-' || ch == '+')
                i++;
        }
        bool exponentValid = false;
        while(i < length)
        {
            ch = StringGetCharacter(value, i);
            if(ch < '0' || ch > '9')
                return false;
            exponentValid = true;
            i++;
        }
        return exponentValid && hasDigits;
    }

    static bool ParseDoubleField(const string value, double &parsed)
    {
        parsed = StringToDouble(value);
        return IsNumericField(value) && MathIsValidNumber(parsed);
    }

    static bool ParseIntegerField(const string value, long &parsed)
    {
        int length = StringLen(value);
        if(length == 0)
            return false;
        int offset = value[0] == '-' || value[0] == '+' ? 1 : 0;
        if(offset >= length)
            return false;
        for(int i = offset; i < length; i++)
        {
            if(value[i] < '0' || value[i] > '9')
                return false;
        }
        parsed = StringToInteger(value);
        return MathIsValidNumber(parsed) && IntegerToString(parsed) == value;
    }

    static bool ParseBooleanField(const string value, bool &parsed)
    {
        long numericValue = 0;
        if(!ParseIntegerField(value, numericValue) || numericValue < 0 || numericValue > 1)
            return false;
        parsed = numericValue == 1;
        return true;
    }

    static bool IsSupportedJournalRowWidth(const int count)
    {
        return count == 17 || count == 22 || count == 25;
    }

    static bool IsSupportedJournalHeader(const string header)
    {
        const string expectedHeader = "ticket,symbol,orderType,lot,price,sl,tp,magic,submitTime,timeoutMs,confirmed,expired,idempotencyKey,retryCount,persisted,persistedTime,comment,requestId,riskReservedPct,journalState,filledVolume,filledValue,executionSource,reservationOwnerTag,durableOwnership";
        string expectedFields[];
        string actualFields[];
        int expectedCount = StringSplit(expectedHeader, ',', expectedFields);
        int count = StringSplit(header, ',', actualFields);
        if(count != 17 && count != 22 && count != 25)
            return false;
        for(int i = 0; i < count; i++)
        {
            if(actualFields[i] != expectedFields[i])
                return false;
        }
        return true;
    }

    static bool HasConsistentTerminalEvidence(const ENUM_ASYNC_JOURNAL_STATE journalState,
                                              const ulong ticket, const bool confirmed,
                                              const bool expired, const double filledVolume,
                                              const double filledValue)
    {
        if((filledVolume > 0.0 && filledValue <= 0.0) ||
           (filledVolume <= 0.0 && filledValue > 0.0))
            return false;
        if(confirmed && journalState != ASYNC_JOURNAL_RESOLVED)
            return false;
        if(journalState == ASYNC_JOURNAL_RESOLVED)
        {
            if(ticket == 0 || !confirmed)
                return false;
            if(filledVolume > 0.0 && expired)
                return false;
            if(filledVolume <= 0.0 && !expired)
                return false;
            return true;
        }
        if(journalState == ASYNC_JOURNAL_FAILED &&
           (confirmed || !expired || filledVolume > 0.0 || filledValue > 0.0))
            return false;
        return true;
    }

    static bool PersistAsyncTradeRequest(const SAsyncTradeRequest &asyncTrade)
    {
        if(MQLInfoInteger(MQL_TESTER))
            return true;

        if(!IsCsvSafe(asyncTrade.symbol) || !IsCsvSafe(asyncTrade.idempotencyKey) ||
           !IsCsvSafe(asyncTrade.comment) || !IsCsvSafe(asyncTrade.requestId) ||
           !IsCsvSafe(asyncTrade.reservationOwnerTag))
        {
            PrintFormat("[ASYNC-PERSIST] ERROR: Unsafe journal field; record remains unresolved: %s", asyncTrade.requestId);
            return false;
        }

        string fileName = "async_trades_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".csv";
        // FILE_READ|FILE_WRITE + FileSeek(SEEK_END), not FILE_WRITE alone: FILE_WRITE truncates,
        // which would erase the persisted rows a restart replays.
        int handle = FileOpen(fileName, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON);
        if(handle == INVALID_HANDLE)
        {
            PrintFormat("[ASYNC-PERSIST] ERROR: Cannot open %s for writing", fileName);
            return false;
        }
        FileSeek(handle, 0, SEEK_END);

        bool writeHeader = (FileSize(handle) == 0);

        if(writeHeader)
        {
            FileWrite(handle, "ticket,symbol,orderType,lot,price,sl,tp,magic,submitTime,timeoutMs,confirmed,expired,idempotencyKey,retryCount,persisted,persistedTime,comment,requestId,riskReservedPct,journalState,filledVolume,filledValue,executionSource,reservationOwnerTag,durableOwnership");
        }

        string line = StringFormat("%I64u,%s,%s,%.16g,%.16g,%.16g,%.16g,%I64u,%I64d,%d,%d,%d,%s,%d,%d,%I64d,%s,%s,%.16g,%d,%.16g,%.16g,%d,%s,%d",
                                   asyncTrade.ticket,
                                   asyncTrade.symbol,
                                   EnumToString(asyncTrade.orderType),
                                   asyncTrade.lot,
                                   asyncTrade.price,
                                   asyncTrade.sl,
                                   asyncTrade.tp,
                                   asyncTrade.magic,
                                   asyncTrade.submitTime,
                                   asyncTrade.timeoutMs,
                                   asyncTrade.confirmed ? 1 : 0,
                                   asyncTrade.expired ? 1 : 0,
                                   asyncTrade.idempotencyKey,
                                   asyncTrade.retryCount,
                                   asyncTrade.persisted ? 1 : 0,
                                   asyncTrade.persistedTime,
                                   asyncTrade.comment,
                                   asyncTrade.requestId,
                                   asyncTrade.riskReservedPct,
                                   (int)asyncTrade.journalState,
                                   asyncTrade.filledVolume,
                                   asyncTrade.filledValue,
                                   (int)asyncTrade.executionSource,
                                   asyncTrade.reservationOwnerTag,
                                   asyncTrade.durableOwnership ? 1 : 0);

        uint bytesWritten = FileWrite(handle, line);
        FileFlush(handle);
        FileClose(handle);
        return bytesWritten > 0;
    }

// Replay async trade requests from CSV on EA restart
    void ReplayAsyncTradeRequests(const long magicBase, const long magicRangeMax)
    {
        if(m_asyncReplayComplete)
            return;

        m_asyncReplayComplete = false;
        if(MQLInfoInteger(MQL_TESTER))
        {
            m_asyncReplayComplete = true;
            return;
        }

        if(magicBase <= 0)
        {
            PrintFormat("[ASYNC-REPLAY] Invalid magic base=%I64d; asynchronous sending remains blocked", magicBase);
            return;
        }

        long effectiveMagicMax = magicRangeMax;
        if(effectiveMagicMax < magicBase)
            effectiveMagicMax = magicBase;

        string fileName = "async_trades_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".csv";
        if(!FileIsExist(fileName, FILE_COMMON))
        {
            m_asyncReplayComplete = true;
            PrintFormat("[ASYNC-REPLAY] No journal exists yet: %s", fileName);
            return;
        }

        int handle = FileOpen(fileName, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON);
        if(handle == INVALID_HANDLE)
        {
            PrintFormat("[ASYNC-REPLAY] Cannot read existing journal %s; asynchronous sending remains blocked", fileName);
            return;
        }

        SAsyncTradeRequest latestRequests[];
        int latestCount = 0;
        bool replayValid = true;
        bool sawHeader = false;
        string line;

        while(!FileIsEnding(handle))
        {
            line = FileReadString(handle);
            if(StringLen(line) == 0) continue;

            if(!sawHeader)
            {
                if(!IsSupportedJournalHeader(line))
                {
                    PrintFormat("[ASYNC-REPLAY] Invalid journal header; asynchronous sending remains blocked: %s", line);
                    replayValid = false;
                    break;
                }
                sawHeader = true;
                continue;
            }

            string fields[];
            int count = StringSplit(line, ',', fields);
            if(count < 8)
            {
                PrintFormat("[ASYNC-REPLAY] Truncated row cannot be scoped safely; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }

            long parsedMagic = 0;
            if(!ParseIntegerField(fields[7], parsedMagic) || parsedMagic <= 0)
            {
                PrintFormat("[ASYNC-REPLAY] Invalid magic field; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }
            if(parsedMagic < magicBase || parsedMagic > effectiveMagicMax)
                continue;

            if(!IsSupportedJournalRowWidth(count))
            {
                PrintFormat("[ASYNC-REPLAY] Invalid in-scope row shape; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }

            long ticketValue = 0;
            long submitValue = 0;
            long persistedValue = 0;
            long timeoutValue = 0;
            long retryValue = 0;
            long stateValue = 0;
            ulong ticket = 0;
            string symbol = fields[1];
            ENUM_ORDER_TYPE orderType = CTradeDescriptor::OrderTypeFromString(fields[2]);
            double lot = 0.0;
            double price = 0.0;
            double sl = 0.0;
            double tp = 0.0;
            datetime submitTime = 0;
            int timeoutMs = 0;
            bool confirmed = false;
            bool expired = false;
            string idempotencyKey = fields[12];
            int retryCount = 0;
            bool persisted = false;
            datetime persistedTime = 0;
            string comment = fields[16];
            string requestId = idempotencyKey;
            double riskReservedPct = 0.0;
            ENUM_ASYNC_JOURNAL_STATE journalState = ASYNC_JOURNAL_PENDING;
            double filledVolume = 0.0;
            double filledValue = 0.0;
            ENUM_ASYNC_EXECUTION_SOURCE executionSource = ASYNC_EXEC_ASYNC;
            string reservationOwnerTag = idempotencyKey;
            bool durableOwnership = true;

            if(!ParseIntegerField(fields[0], ticketValue) || ticketValue < 0 ||
               !ParseDoubleField(fields[3], lot) || lot <= 0.0 ||
               !ParseDoubleField(fields[4], price) || price < 0.0 ||
               !ParseDoubleField(fields[5], sl) || sl < 0.0 ||
               !ParseDoubleField(fields[6], tp) || tp < 0.0 ||
               !ParseIntegerField(fields[8], submitValue) || submitValue < 0 ||
               !ParseIntegerField(fields[9], timeoutValue) || timeoutValue < 0 || timeoutValue > INT_MAX ||
               !ParseBooleanField(fields[10], confirmed) ||
               !ParseBooleanField(fields[11], expired) ||
               !ParseIntegerField(fields[13], retryValue) || retryValue < 0 || retryValue > INT_MAX ||
               !ParseBooleanField(fields[14], persisted) ||
               !ParseIntegerField(fields[15], persistedValue) || persistedValue < 0 ||
               symbol == "" || idempotencyKey == "" ||
               !IsCsvSafe(symbol) || !IsCsvSafe(idempotencyKey) || !IsCsvSafe(comment) ||
               (orderType != ORDER_TYPE_BUY && orderType != ORDER_TYPE_SELL))
            {
                PrintFormat("[ASYNC-REPLAY] Invalid core row; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }
            ticket = (ulong)ticketValue;
            submitTime = (datetime)submitValue;
            timeoutMs = (int)timeoutValue;
            retryCount = (int)retryValue;
            persistedTime = (datetime)persistedValue;

            if(count >= 22)
            {
                requestId = fields[17];
                if(!ParseDoubleField(fields[18], riskReservedPct) ||
                   !ParseIntegerField(fields[19], stateValue) ||
                   stateValue < ASYNC_JOURNAL_PREPARED || stateValue > ASYNC_JOURNAL_RESOLVED ||
                   !MathIsValidNumber(riskReservedPct) || riskReservedPct < 0.0 || requestId == "" ||
                   idempotencyKey == "" || !IsCsvSafe(requestId))
                {
                    PrintFormat("[ASYNC-REPLAY] Invalid lifecycle row; asynchronous sending remains blocked: %s", line);
                    replayValid = false;
                    continue;
                }
                journalState = (ENUM_ASYNC_JOURNAL_STATE)stateValue;
                if(!ParseDoubleField(fields[20], filledVolume) || filledVolume < 0.0 ||
                   !ParseDoubleField(fields[21], filledValue) || filledValue < 0.0)
                {
                    PrintFormat("[ASYNC-REPLAY] Invalid fill totals; asynchronous sending remains blocked: %s", line);
                    replayValid = false;
                    continue;
                }
                if(count >= 25)
                {
                    long sourceValue = 0;
                    reservationOwnerTag = fields[23];
                    if(!ParseIntegerField(fields[22], sourceValue) ||
                       !ParseBooleanField(fields[24], durableOwnership) ||
                       (sourceValue != ASYNC_EXEC_ASYNC && sourceValue != ASYNC_EXEC_SYNC) ||
                       !IsCsvSafe(reservationOwnerTag) ||
                       (sourceValue == ASYNC_EXEC_SYNC &&
                        (!durableOwnership || reservationOwnerTag == "" || riskReservedPct <= 0.0)))
                    {
                        PrintFormat("[ASYNC-REPLAY] Invalid execution ownership; asynchronous sending remains blocked: %s", line);
                        replayValid = false;
                        continue;
                    }
                    executionSource = (ENUM_ASYNC_EXECUTION_SOURCE)sourceValue;
                    if(reservationOwnerTag == "")
                        reservationOwnerTag = idempotencyKey;
                }
            }
            else if(requestId == "")
            {
                PrintFormat("[ASYNC-REPLAY] Legacy row has no stable idempotency key; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }

            if(count == 17 && confirmed)
            {
                PrintFormat("[ASYNC-REPLAY] Legacy confirmation lacks fill evidence; broker reconciliation required: %s", line);
                confirmed = false;
                journalState = ASYNC_JOURNAL_PENDING;
            }

            if(!HasConsistentTerminalEvidence(journalState, ticket, confirmed, expired,
                                              filledVolume, filledValue))
            {
                PrintFormat("[ASYNC-REPLAY] Inconsistent terminal evidence; asynchronous sending remains blocked: %s", line);
                replayValid = false;
                continue;
            }

            SAsyncTradeRequest recovered;
            recovered.requestId = requestId;
            recovered.riskReservedPct = riskReservedPct;
            recovered.journalState = journalState;
            recovered.ticket = ticket;
            recovered.symbol = symbol;
            recovered.orderType = orderType;
            recovered.lot = lot;
            recovered.price = price;
            recovered.sl = sl;
            recovered.tp = tp;
            recovered.magic = (ulong)parsedMagic;
            recovered.submitTime = submitTime;
            recovered.timeoutMs = timeoutMs;
            recovered.confirmed = confirmed;
            recovered.expired = expired;
            recovered.idempotencyKey = idempotencyKey;
            recovered.retryCount = retryCount;
            recovered.persisted = persisted;
            recovered.persistedTime = persistedTime;
            recovered.comment = comment;
            recovered.filledVolume = filledVolume;
            recovered.filledValue = filledValue;
            recovered.executionSource = executionSource;
            recovered.reservationOwnerTag = reservationOwnerTag;
            recovered.durableOwnership = durableOwnership;

            int existing = -1;
            for(int i = 0; i < latestCount; i++)
            {
                if(latestRequests[i].requestId == requestId)
                {
                    existing = i;
                    break;
                }
            }

            if(existing >= 0)
            {
                if(!JournalTransitionAllowed(latestRequests[existing], recovered))
                {
                    PrintFormat("[ASYNC-REPLAY] Immutable identity or lifecycle transition violated; asynchronous sending remains blocked: %s",
                                recovered.requestId);
                    replayValid = false;
                    continue;
                }
                latestRequests[existing] = recovered;
            }
            else
            {
                if(ArrayResize(latestRequests, latestCount + 1) != latestCount + 1)
                {
                    Print("[ASYNC-REPLAY] Request map allocation failed; asynchronous sending remains blocked");
                    replayValid = false;
                    break;
                }
                latestRequests[latestCount++] = recovered;
            }
        }

        FileClose(handle);
        if(!sawHeader)
        {
            PrintFormat("[ASYNC-REPLAY] Journal has no readable header: %s", fileName);
            replayValid = false;
        }

        int replayed = 0;
        for(int i = 0; i < latestCount; i++)
        {
            SAsyncTradeRequest recovered = latestRequests[i];
            bool duplicateKey = false;
            for(int j = 0; j < latestCount; j++)
            {
                if(j != i && latestRequests[j].idempotencyKey == recovered.idempotencyKey)
                {
                    duplicateKey = true;
                    break;
                }
            }
            if(recovered.idempotencyKey == "" || duplicateKey ||
               !RememberIdempotencyKey(recovered.idempotencyKey))
            {
                PrintFormat("[ASYNC-REPLAY] Invalid or duplicate idempotency key; asynchronous sending remains blocked: %s",
                            recovered.idempotencyKey);
                replayValid = false;
                continue;
            }

            if(recovered.journalState == ASYNC_JOURNAL_FAILED ||
               recovered.journalState == ASYNC_JOURNAL_RESOLVED ||
               recovered.confirmed)
               continue;

            if(recovered.journalState != ASYNC_JOURNAL_PREPARED &&
               recovered.journalState != ASYNC_JOURNAL_PENDING &&
               recovered.journalState != ASYNC_JOURNAL_QUARANTINED)
            {
                replayValid = false;
                continue;
            }

            recovered.persisted = true;
            if(recovered.journalState == ASYNC_JOURNAL_QUARANTINED)
            {
                int qidx = ArraySize(m_quarantineTrades);
                if(ArrayResize(m_quarantineTrades, qidx + 1) != qidx + 1)
                {
                    replayValid = false;
                    break;
                }
                m_quarantineTrades[qidx] = recovered;
            }
            else
            {
                int pidx = ArraySize(m_pendingAsyncTrades);
                if(ArrayResize(m_pendingAsyncTrades, pidx + 1) != pidx + 1)
                {
                    replayValid = false;
                    break;
                }
                m_pendingAsyncTrades[pidx] = recovered;
            }
            replayed++;
        }

        m_asyncReplayComplete = replayValid;
        PrintFormat("[ASYNC-REPLAY] Recovered %d unresolved in-scope request(s) | complete=%s | magic=%I64d..%I64d",
                    replayed, m_asyncReplayComplete ? "true" : "false", magicBase, effectiveMagicMax);
    }

};

#endif // CORE_TRADING_TRADE_MGR_ASYNC_EXECUTOR_MQH

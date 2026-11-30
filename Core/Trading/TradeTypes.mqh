// Shared trade type definitions for modular trade components
#property copyright "Copyright 2024, Windsurf AI"
#property link      "https://www.windsurf.ai"
#property version   "2.00"
#property strict

#ifndef CORE_TRADE_TYPES_MQH
#define CORE_TRADE_TYPES_MQH

#define DEFAULT_ASYNC_TIMEOUT_MS 5000

// Trade execution receipt - shared across all trade components
struct STradeExecutionReceipt
{
    bool accepted;
    bool submissionUncertain;
    bool partialFill;
    uint retcode;
    uint requestId;
    int retryCount;
    ulong orderTicket;
    ulong dealTicket;
    double requestedVolume;
    double filledVolume;
    double requestedPrice;
    double averagePrice;
    double slippagePoints;
    ulong roundTripMs;
    datetime submitTime;
    double stopLoss;
    double takeProfit;
    string symbol;
    string note;

    STradeExecutionReceipt()
    {
        accepted = false;
        submissionUncertain = false;
        partialFill = false;
        retcode = 0;
        requestId = 0;
        retryCount = 0;
        orderTicket = 0;
        dealTicket = 0;
        requestedVolume = 0.0;
        filledVolume = 0.0;
        requestedPrice = 0.0;
        averagePrice = 0.0;
        slippagePoints = 0.0;
        roundTripMs = 0;
        submitTime = 0;
        stopLoss = 0.0;
        takeProfit = 0.0;
        symbol = "";
        note = "";
    }
};

enum ENUM_ASYNC_EXECUTION_SOURCE
{
    ASYNC_EXEC_ASYNC = 0,
    ASYNC_EXEC_SYNC = 1
};

// Async trade request tracking
enum ENUM_ASYNC_JOURNAL_STATE
{
    ASYNC_JOURNAL_PREPARED = 0,
    ASYNC_JOURNAL_PENDING = 1,
    ASYNC_JOURNAL_QUARANTINED = 2,
    ASYNC_JOURNAL_FAILED = 3,
    ASYNC_JOURNAL_RESOLVED = 4
};

struct SAsyncTradeRequest
{
    string requestId;       // Stable identifier shared by every journal event for this submission
    double riskReservedPct; // Exact risk reservation supplied before async submission
    ENUM_ASYNC_JOURNAL_STATE journalState;
    ulong ticket;           // Order ticket assigned by broker
    string symbol;          // Trading symbol
    ENUM_ORDER_TYPE orderType;  // Order type (BUY/SELL)
    double lot;             // Lot size
    double price;           // Expected execution price
    double sl;              // Stop loss
    double tp;              // Take profit
    ulong magic;            // Magic number
    datetime submitTime;    // When the request was submitted
    int timeoutMs;          // Confirmation timeout in milliseconds
    bool confirmed;         // Whether the trade was confirmed
    bool expired;           // Whether the request timed out
    string comment;         // Trade comment
    STradeExecutionReceipt executionReceipt;  // Execution details

    // FIX: Idempotency key for deduplication (UUID)
    string idempotencyKey;  // Unique key to detect duplicate submissions

    // FIX: Persistence fields
    int retryCount;         // Number of retry attempts
    bool persisted;         // Whether this request has been persisted to CSV
    datetime persistedTime; // When this was persisted

    double filledVolume;    // Sum of deal volumes seen for this order
    double filledValue;     // Sum of deal price*volume, for the average fill price
    ENUM_ASYNC_EXECUTION_SOURCE executionSource;
    string reservationOwnerTag;
    bool durableOwnership;

    SAsyncTradeRequest() : riskReservedPct(0.0), journalState(ASYNC_JOURNAL_PREPARED),
                           ticket(0), orderType(ORDER_TYPE_BUY), lot(0), price(0),
                           sl(0), tp(0), magic(0), submitTime(0), timeoutMs(DEFAULT_ASYNC_TIMEOUT_MS),
                           confirmed(false), expired(false), retryCount(0), persisted(false), persistedTime(0),
                           filledVolume(0), filledValue(0), executionSource(ASYNC_EXEC_ASYNC),
                           reservationOwnerTag(""), durableOwnership(false)
    {
        requestId = "";
    }
};

string NormalizeBrokerComment(const string comment)
{
    const int maxCommentLength = 31;
    return (StringLen(comment) > maxCommentLength)
           ? StringSubstr(comment, 0, maxCommentLength)
           : comment;
}

// The broker comment is the crash-safe lineage because it survives a lost order ticket.
string BuildAsyncBrokerLineage(const string stableKey)
{
    if(stableKey == "")
        return "";

    uint first = 5381;
    uint second = 52711;
    int length = StringLen(stableKey);
    for(int i = 0; i < length; i++)
    {
        uint character = (uint)StringGetCharacter(stableKey, i);
        first = ((first << 5) + first) + character;
        second = ((second << 7) + second) + character + first;
    }
    return StringFormat("AT:%08X%08X", first, second);
}

// Anonymous submissions cannot be reconciled by ticket. Match only a unique broker order
// with the same immutable request attributes; ambiguity keeps risk reserved.
ulong FindUniqueAsyncOrderTicket(const SAsyncTradeRequest &request,
                                 const ulong &excludedTickets[],
                                 const int anonymousIntentCount)
{
    if(anonymousIntentCount > 1 || request.symbol == "" || request.magic == 0 ||
       !(request.lot > 0.0) || request.comment == "")
        return 0;

    datetime historyFrom = (request.submitTime > 1) ? request.submitTime - 1 : 0;
    if(!HistorySelect(historyFrom, TimeCurrent() + 60))
        return 0;

    double point = SymbolInfoDouble(request.symbol, SYMBOL_POINT);
    double priceTolerance = (point > 0.0 && MathIsValidNumber(point)) ? point * 1e-6 : 1e-15;
    ulong candidate = 0;
    int candidateCount = 0;
    int historyCount = HistoryOrdersTotal();

    for(int i = 0; i < historyCount; i++)
    {
        ulong ticket = HistoryOrderGetTicket(i);
        if(ticket == 0 || HistoryOrderGetString(ticket, ORDER_SYMBOL) != request.symbol ||
           (ulong)HistoryOrderGetInteger(ticket, ORDER_MAGIC) != request.magic ||
           (ENUM_ORDER_TYPE)HistoryOrderGetInteger(ticket, ORDER_TYPE) != request.orderType ||
           HistoryOrderGetString(ticket, ORDER_COMMENT) != request.comment ||
           MathAbs(HistoryOrderGetDouble(ticket, ORDER_VOLUME_INITIAL) - request.lot) > 1e-8 ||
           MathAbs(HistoryOrderGetDouble(ticket, ORDER_SL) - request.sl) > priceTolerance ||
           MathAbs(HistoryOrderGetDouble(ticket, ORDER_TP) - request.tp) > priceTolerance ||
           (datetime)HistoryOrderGetInteger(ticket, ORDER_TIME_SETUP) < historyFrom)
            continue;

        bool excluded = false;
        for(int j = 0; j < ArraySize(excludedTickets); j++)
        {
            if(excludedTickets[j] == ticket)
            {
                excluded = true;
                break;
            }
        }
        if(excluded)
            continue;

        candidate = ticket;
        candidateCount++;
        if(candidateCount > 1)
            return 0;
    }

    int liveCount = OrdersTotal();
    for(int i = 0; i < liveCount; i++)
    {
        ulong ticket = OrderGetTicket(i);
        if(ticket == 0 || HistoryOrderSelect(ticket) ||
           OrderGetString(ORDER_SYMBOL) != request.symbol ||
           (ulong)OrderGetInteger(ORDER_MAGIC) != request.magic ||
           (ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE) != request.orderType ||
           OrderGetString(ORDER_COMMENT) != request.comment ||
           MathAbs(OrderGetDouble(ORDER_VOLUME_INITIAL) - request.lot) > 1e-8 ||
           MathAbs(OrderGetDouble(ORDER_SL) - request.sl) > priceTolerance ||
           MathAbs(OrderGetDouble(ORDER_TP) - request.tp) > priceTolerance ||
           (datetime)OrderGetInteger(ORDER_TIME_SETUP) < historyFrom)
            continue;

        bool excluded = false;
        for(int j = 0; j < ArraySize(excludedTickets); j++)
        {
            if(excludedTickets[j] == ticket)
            {
                excluded = true;
                break;
            }
        }
        if(excluded)
            continue;

        candidate = ticket;
        candidateCount++;
        if(candidateCount > 1)
            return 0;
    }

    return (candidateCount == 1) ? candidate : 0;
}

// Smart order routing parameters
struct SSmartOrderParams
{
    bool shouldTrade;
    uint recommendedSlippage;
    ENUM_ORDER_TYPE_FILLING recommendedFillMode;
    string reason;

    SSmartOrderParams() : shouldTrade(true), recommendedSlippage(0), recommendedFillMode(ORDER_FILLING_FOK), reason("") {}
};

struct ExecutionQualityMetrics
{
    int totalOrders;
    int filledOrders;
    int partialFills;
    int rejectedOrders;
    double totalSlippagePoints;
    double totalSpreadCost;
    double totalLatencyMs;
    double maxSlippagePoints;
    double maxLatencyMs;
    datetime lastUpdateTime;

    ExecutionQualityMetrics() : totalOrders(0), filledOrders(0), partialFills(0), rejectedOrders(0),
                               totalSlippagePoints(0), totalSpreadCost(0), totalLatencyMs(0),
                               maxSlippagePoints(0), maxLatencyMs(0), lastUpdateTime(0) {}
};

// Trade statistics per symbol
struct SSymbolTradeStats
{
    string symbol;
    int totalTrades;
    int winningTrades;
    int losingTrades;
    double totalProfit;
    double totalLoss;
    double grossProfit;
    double grossLoss;
    double maxWin;
    double maxLoss;
    double maxDrawdown;
    double avgWin;
    double avgLoss;
    double winRate;
    double profitFactor;
    double expectancy;
    double sharpeRatio;
    datetime firstTradeTime;
    datetime lastTradeTime;
    int consecutiveWins;
    int consecutiveLosses;
    int maxConsecutiveWins;
    int maxConsecutiveLosses;
    double avgHoldTimeHours;
    double bestTradeProfit;
    double worstTradeLoss;

    SSymbolTradeStats() : symbol(""), totalTrades(0), winningTrades(0), losingTrades(0),
                         totalProfit(0), totalLoss(0), grossProfit(0), grossLoss(0),
                         maxWin(0), maxLoss(0), maxDrawdown(0), avgWin(0), avgLoss(0),
                         winRate(0), profitFactor(0), expectancy(0), sharpeRatio(0),
                         firstTradeTime(0), lastTradeTime(0), consecutiveWins(0), consecutiveLosses(0),
                         maxConsecutiveWins(0), maxConsecutiveLosses(0), avgHoldTimeHours(0),
                         bestTradeProfit(0), worstTradeLoss(0) {}
};

// Trade statistics per magic number
struct SMagicTradeStats
{
    ulong magicNumber;
    int totalTrades;
    int winningTrades;
    int losingTrades;
    double totalProfit;
    double totalLoss;
    double grossProfit;
    double grossLoss;
    double maxWin;
    double maxLoss;
    double maxDrawdown;
    double avgWin;
    double avgLoss;
    double winRate;
    double profitFactor;
    double expectancy;
    double sharpeRatio;
    datetime firstTradeTime;
    datetime lastTradeTime;
    int consecutiveWins;
    int consecutiveLosses;
    int maxConsecutiveWins;
    int maxConsecutiveLosses;
    double avgHoldTimeHours;
    double bestTradeProfit;
    double worstTradeLoss;

    SMagicTradeStats() : magicNumber(0), totalTrades(0), winningTrades(0), losingTrades(0),
                        totalProfit(0), totalLoss(0), grossProfit(0), grossLoss(0),
                        maxWin(0), maxLoss(0), maxDrawdown(0), avgWin(0), avgLoss(0),
                        winRate(0), profitFactor(0), expectancy(0), sharpeRatio(0),
                        firstTradeTime(0), lastTradeTime(0), consecutiveWins(0), consecutiveLosses(0),
                        maxConsecutiveWins(0), maxConsecutiveLosses(0), avgHoldTimeHours(0),
                        bestTradeProfit(0), worstTradeLoss(0) {}
};

// Position management parameters
struct SPositionParams
{
    double breakevenTrigger;
    double breakevenBuffer;
    double trailStart;
    double trailDistance;
    double trailStep;
    double partialClosePct;
    double partialCloseTrigger;
    bool enableBreakeven;
    bool enableTrailing;
    bool enablePartialClose;
    bool enablePyramiding;
    double pyramidTrigger;
    double pyramidVolumeMultiplier;
    int maxPyramidEntries;

    SPositionParams() : breakevenTrigger(0), breakevenBuffer(0), trailStart(0), trailDistance(0), trailStep(0),
                       partialClosePct(0), partialCloseTrigger(0), enableBreakeven(false), enableTrailing(false),
                       enablePartialClose(false), enablePyramiding(false), pyramidTrigger(0), pyramidVolumeMultiplier(0),
                       maxPyramidEntries(0) {}
};

struct STradeValidationResult
{
    bool isValid;
    string rejectionReason;
    uint rejectionCode;
    double recommendedVolume;
    double maxAllowedVolume;
    double riskAmount;
    double riskPercent;

    STradeValidationResult() : isValid(true), rejectionReason(""), rejectionCode(0),
                              recommendedVolume(0), maxAllowedVolume(0), riskAmount(0), riskPercent(0) {}
};

#endif // CORE_TRADE_TYPES_MQH

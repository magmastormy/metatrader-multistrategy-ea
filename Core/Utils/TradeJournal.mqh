// Trade Journal - persistent CSV open/close log used to reconcile orphaned positions
// after a crash or an external close.
#property copyright "Copyright 2024, MiMoCode"
#property link      ""
#property version   "1.00"
#property strict

#ifndef CORE_TRADE_JOURNAL_MQH
#define CORE_TRADE_JOURNAL_MQH

#include "MagicRange.mqh"

void WriteTradeJournalEntry(const string &action, ulong ticket, const string &symbol,
                            ENUM_ORDER_TYPE type, double volume, double price,
                            double sl, double tp, long magic, const string &reason)
{
    string fileName = "trade_journal_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".csv";
    int handle = FileOpen(fileName, FILE_WRITE | FILE_READ | FILE_CSV | FILE_COMMON, ',');
    if(handle == INVALID_HANDLE)
    {
        PrintFormat("[JOURNAL] Failed to open journal file: %s", fileName);
        return;
    }

    FileSeek(handle, 0, SEEK_END);
    FileWrite(handle,
              TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS),
              action,
              IntegerToString(ticket),
              symbol,
              EnumToString(type),
              DoubleToString(volume, 2),
              DoubleToString(price, 5),
              DoubleToString(sl, 5),
              DoubleToString(tp, 5),
              IntegerToString(magic),
              reason);
    FileClose(handle);
}

void JournalTradeOpen(ulong ticket, const string &symbol, ENUM_ORDER_TYPE type,
                      double volume, double price, double sl, double tp,
                      long magic, const string &reason)
{
    WriteTradeJournalEntry("OPEN", ticket, symbol, type, volume, price, sl, tp, magic, reason);
    PrintFormat("[JOURNAL-OPEN] ticket=%I64u | %s %s %.2f @ %.5f | SL=%.5f TP=%.5f | magic=%d | %s",
                ticket, EnumToString(type), symbol, volume, price, sl, tp, magic, reason);
}

void JournalTradeClose(ulong ticket, const string &symbol, ENUM_ORDER_TYPE type,
                       double volume, double exitPrice, double sl, double tp,
                       long magic, double profit, const string &reason)
{
    string closeReason = reason + " | P&L=" + DoubleToString(profit, 2);
    WriteTradeJournalEntry("CLOSE", ticket, symbol, type, volume, exitPrice, sl, tp, magic,
                           closeReason);
    PrintFormat("[JOURNAL-CLOSE] ticket=%I64u | %s %s %.2f @ %.5f | P&L=%.2f | %s",
                ticket, EnumToString(type), symbol, volume, exitPrice, profit, reason);
}

#endif // CORE_TRADE_JOURNAL_MQH

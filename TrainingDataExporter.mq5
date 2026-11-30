#property strict
#property version "3.00"

#include "Core\AI\AIFeatureVectorBuilder.mqh"

input group "Native 70-feature dataset"
input string          InpExportSymbols        = "Crash 1000 Index,Boom 1000 Index,Volatility 75 Index,Volatility 10 (1s) Index,Jump 10 Index,Jump 25 Index,Step Index,Step Index 200,EURUSD,AUDUSD,GBPUSD,USDJPY,GBPJPY";
input ENUM_TIMEFRAMES InpExportTimeframe      = PERIOD_H1;
input datetime        InpFromDate             = D'2020.01.01 00:00:00';
input datetime        InpToDate               = 0;
input string          InpOutputDir            = "AITraining_Native70";

input group "Hard limits and resume"
input ulong           InpMaxDatasetBytes      = 40000000000;
input int             InpChunkDays            = 90;
input int             InpWarmupBars           = 512;
input int             InpHistoryWaitMs        = 15000;
input bool            InpResumeCompleted      = true;

#define EXPORT_OVERHEAD_RESERVE 2097152
#define NATIVE70_HARD_MAX_DATASET_BYTES 40000000000
#define EXPORT_WARMUP_BAR_COUNT 512

ulong g_datasetBytes = 0;
bool g_budgetLimited = false;
bool g_sizeScanFailed = false;
string g_runChunks = "";
int g_runChunkCount = 0;
string g_requestedSymbols[];
string g_missingSymbols[];
string g_noRowSymbols[];
string g_incompleteSymbols[];
bool g_symbolHasRows[];
bool g_symbolMissing[];
bool g_symbolIncomplete[];
bool g_symbolVisited[];

string TrimString(string value)
{
    StringTrimLeft(value);
    StringTrimRight(value);
    return value;
}

string SafeFilePart(string value)
{
    StringReplace(value, " ", "_");
    StringReplace(value, "(", "");
    StringReplace(value, ")", "");
    StringReplace(value, ".", "");
    StringReplace(value, "/", "_");
    StringReplace(value, "\\", "_");
    return value;
}

string DatePart(const datetime value)
{
    MqlDateTime parts;
    TimeToStruct(value, parts);
    return StringFormat("%04d%02d%02d", parts.year, parts.mon, parts.day);
}

int FamilyIdForSymbol(const string symbol)
{
    if(StringFind(symbol, "Crash") == 0 || StringFind(symbol, "Boom") == 0)
        return 0;
    if(StringFind(symbol, "Volatility") == 0)
        return 1;
    if(StringFind(symbol, "Step") == 0)
        return 2;
    if(StringFind(symbol, "Jump") == 0)
        return 3;
    return -1;
}

int AssetClassForSymbol(const string symbol)
{
    string upper = symbol;
    StringToUpper(upper);
    if(StringFind(upper, "USD") >= 0 || StringFind(upper, "EUR") >= 0 ||
       StringFind(upper, "GBP") >= 0 || StringFind(upper, "JPY") >= 0 ||
       StringFind(upper, "AUD") >= 0)
        return 0;
    return -1;
}

string BuildCSVHeader()
{
    string header = "symbol,timeframe,date,open,high,low,close,volume,spread";
    for(int i = 0; i < FEATURE_VECTOR_SIZE; i++)
        header += StringFormat(",feature_%02d", i);
    return header + ",family_id,asset_class";
}

ulong HashText(const string text, ulong hash)
{
    for(int i = 0; i < StringLen(text); i++)
    {
        hash ^= (uchar)StringGetCharacter(text, i);
        hash *= 1099511628211;
    }
    return hash;
}

bool TryFileBytes(const string path, ulong &size)
{
    int handle = FileOpen(path, FILE_READ | FILE_BIN);
    if(handle == INVALID_HANDLE)
        return false;
    size = (ulong)FileSize(handle);
    FileClose(handle);
    return true;
}

ulong DirectoryBytes(const string directory)
{
    ulong total = 0;
    string name = "";
    long searchHandle = FileFindFirst(directory + "\\*", name, 0);
    if(searchHandle != INVALID_HANDLE)
    {
        do
        {
            if(StringSubstr(name, StringLen(name) - 1, 1) == "\\")
                continue;
            ulong entrySize = 0;
            if(!TryFileBytes(directory + "\\" + name, entrySize))
            {
                g_sizeScanFailed = true;
                continue;
            }
            total += entrySize;
        }
        while(FileFindNext(searchHandle, name));
        FileFindClose(searchHandle);
    }
    return total;
}

ulong RemainingDatasetBytes()
{
    ulong usableBytes = InpMaxDatasetBytes - EXPORT_OVERHEAD_RESERVE;
    return (g_datasetBytes >= usableBytes) ? 0 : usableBytes - g_datasetBytes;
}

bool FileFnv1a64(const string path, ulong &hash, ulong &bytes, int &lines)
{
    hash = 0xCBF29CE484222325;
    bytes = 0;
    lines = 0;
    int handle = FileOpen(path, FILE_READ | FILE_BIN);
    if(handle == INVALID_HANDLE)
        return false;
    uchar buffer[];
    const int chunkSize = 65536;
    ArrayResize(buffer, chunkSize);
    while(true)
    {
        uint read = FileReadArray(handle, buffer, 0, chunkSize);
        if(read == 0)
            break;
        for(int i = 0; i < (int)read; i++)
        {
            hash ^= (ulong)buffer[i];
            hash *= 0x100000001B3;
            if(buffer[i] == '\n')
                lines++;
        }
        bytes += (ulong)read;
        if(read < (uint)chunkSize)
            break;
    }
    FileClose(handle);
    return bytes > 0;
}

string ReadWholeFile(const string path)
{
    int handle = FileOpen(path, FILE_READ | FILE_TXT | FILE_ANSI);
    if(handle == INVALID_HANDLE)
        return "";
    string value = "";
    while(!FileIsEnding(handle))
    {
        string line = FileReadString(handle);
        if(value != "")
            value += "\r\n";
        value += line;
    }
    FileClose(handle);
    return value;
}

bool MetadataMatchesCsv(const string metadata,
                        const string csvPath,
                        const string signature,
                        const string legacySignature,
                        const datetime chunkStart,
                        const datetime chunkEnd,
                        ulong &csvHash,
                        ulong &csvBytes,
                        int &csvLines)
{
    if(metadata == "")
        return false;

    csvHash = 0;
    csvBytes = 0;
    csvLines = 0;
    if(!FileFnv1a64(csvPath, csvHash, csvBytes, csvLines) || csvLines < 2)
        return false;

    string signatureField = StringFormat("\"signature\":\"%s\"", signature);
    string legacySignatureField = StringFormat("\"signature\":\"%s\"", legacySignature);
    string bytesField = StringFormat("\"bytes\":%I64u", csvBytes);
    string rowsField = StringFormat("\"rows\":%d", csvLines - 1);
    string checksumField = StringFormat("\"checksum\":\"%016I64X\"", csvHash);
    string chunkStartField = StringFormat(
        "\"chunk_start\":\"%s\"", TimeToString(chunkStart, TIME_DATE | TIME_SECONDS)
    );
    string chunkEndField = StringFormat(
        "\"chunk_end\":\"%s\"", TimeToString(chunkEnd, TIME_DATE | TIME_SECONDS)
    );
    int schemaAt = StringFind(metadata, "\"schema_version\":1");
    int featureAt = StringFind(metadata, "\"feature_profile\":\"mt5-native70\"");
    int algorithmAt = StringFind(metadata, "\"checksum_algorithm\":\"fnv1a64\"");
    int tickAt = StringFind(metadata, "\"tick_features\":\"bar-bounded\"");
    int signatureAt = StringFind(metadata, signatureField);
    int legacySignatureAt = StringFind(metadata, legacySignatureField);
    int bytesAt = StringFind(metadata, bytesField);
    int rowsAt = StringFind(metadata, rowsField);
    int checksumAt = StringFind(metadata, checksumField);
    int chunkStartAt = StringFind(metadata, chunkStartField);
    int chunkEndAt = StringFind(metadata, chunkEndField);
    bool legacyScheduleAccepted =
        (legacySignatureAt >= 0 && chunkStartAt < 0 && chunkEndAt < 0);
    if(schemaAt < 0 || featureAt < 0 || algorithmAt < 0 || tickAt < 0 ||
       (signatureAt < 0 && legacySignatureAt < 0) || bytesAt < 0 || rowsAt < 0 ||
       checksumAt < 0 || (!legacyScheduleAccepted &&
                          (chunkStartAt < 0 || chunkEndAt < 0)))
    {
        PrintFormat("[TRAIN-EXPORT] resume mismatch %s hash=%016I64X bytes=%I64u rows=%d fields=%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
                    csvPath, csvHash, csvBytes, csvLines - 1,
                    schemaAt, featureAt, algorithmAt, tickAt,
                    signatureAt, legacySignatureAt, bytesAt, rowsAt, checksumAt,
                    chunkStartAt, chunkEndAt);
        return false;
    }
    return true;
}

bool CompletedChunkMatches(const string donePath,
                           const string signature,
                           const string legacySignature,
                           const datetime chunkStart,
                           const datetime chunkEnd)
{
    if(!InpResumeCompleted)
        return false;
    if(!FileIsExist(donePath))
    {
        PrintFormat("[TRAIN-EXPORT] resume reject %s reason=metadata_missing", donePath);
        return false;
    }
    string csvPath = StringSubstr(donePath, 0, StringLen(donePath) - StringLen(".done.json"));
    string metadata = ReadWholeFile(donePath);
    if(metadata == "")
    {
        PrintFormat("[TRAIN-EXPORT] resume reject %s reason=metadata_unreadable", donePath);
        return false;
    }

    ulong csvHash = 0;
    ulong csvBytes = 0;
    int csvLines = 0;
    if(!MetadataMatchesCsv(metadata, csvPath, signature, legacySignature,
                           chunkStart, chunkEnd, csvHash, csvBytes, csvLines))
        return false;
    return true;
}

bool ValidateExportedCsv(const string csvPath,
                         const string symbol,
                         const datetime chunkStart,
                         const datetime chunkEnd,
                         ulong &hash,
                         ulong &bytes,
                         int &rows,
                         datetime &firstWritten,
                         datetime &lastWritten)
{
    hash = 0;
    bytes = 0;
    rows = 0;
    firstWritten = 0;
    lastWritten = 0;
    int lineCount = 0;
    if(!FileFnv1a64(csvPath, hash, bytes, lineCount) || lineCount < 2)
        return false;

    int handle = FileOpen(csvPath, FILE_READ | FILE_TXT | FILE_ANSI);
    if(handle == INVALID_HANDLE)
        return false;
    if(FileReadString(handle) != BuildCSVHeader())
    {
        FileClose(handle);
        return false;
    }

    datetime previous = 0;
    int familyId = FamilyIdForSymbol(symbol);
    int assetClass = AssetClassForSymbol(symbol);
    while(!FileIsEnding(handle))
    {
        string line = FileReadString(handle);
        string fields[];
        if(StringSplit(line, ',', fields) != 9 + FEATURE_VECTOR_SIZE + 2 ||
           fields[0] != symbol || fields[1] != EnumToString(InpExportTimeframe))
        {
            FileClose(handle);
            return false;
        }

        datetime timestamp = StringToTime(fields[2]);
        if(timestamp < chunkStart || timestamp > chunkEnd ||
           (rows > 0 && timestamp <= previous))
        {
            FileClose(handle);
            return false;
        }

        double open = StringToDouble(fields[3]);
        double high = StringToDouble(fields[4]);
        double low = StringToDouble(fields[5]);
        double close = StringToDouble(fields[6]);
        double volume = StringToDouble(fields[7]);
        double spread = StringToDouble(fields[8]);
        if(!MathIsValidNumber(open) || !MathIsValidNumber(high) ||
           !MathIsValidNumber(low) || !MathIsValidNumber(close) ||
           !MathIsValidNumber(volume) || !MathIsValidNumber(spread) ||
           open <= 0.0 || high <= 0.0 || low <= 0.0 || close <= 0.0 ||
           volume < 0.0 || spread < 0.0 ||
           high < MathMax(open, MathMax(close, low)) ||
           low > MathMin(open, MathMin(close, high)))
        {
            FileClose(handle);
            return false;
        }

        for(int feature = 0; feature < FEATURE_VECTOR_SIZE; feature++)
        {
            double value = StringToDouble(fields[9 + feature]);
            if(!MathIsValidNumber(value))
            {
                FileClose(handle);
                return false;
            }
        }
        if((int)StringToInteger(fields[9 + FEATURE_VECTOR_SIZE]) != familyId ||
           (int)StringToInteger(fields[10 + FEATURE_VECTOR_SIZE]) != assetClass)
        {
            FileClose(handle);
            return false;
        }

        previous = timestamp;
        if(rows == 0)
            firstWritten = timestamp;
        lastWritten = timestamp;
        rows++;
    }
    FileClose(handle);
    return rows > 0 && rows == lineCount - 1;
}

string BuildChunkMetadata(const string fileName,
                          const string symbol,
                          const datetime firstWritten,
                          const datetime lastWritten,
                          const datetime chunkStart,
                          const datetime chunkEnd,
                          const int rows,
                          const ulong fileBytes,
                          const ulong checksum,
                          const string signature)
{
    return StringFormat(
        "{\"schema_version\":1,\"file\":\"%s\",\"symbol\":\"%s\",\"timeframe\":\"%s\","
        "\"start\":\"%s\",\"end\":\"%s\",\"chunk_start\":\"%s\",\"chunk_end\":\"%s\","
        "\"rows\":%d,\"bytes\":%I64u,\"checksum_algorithm\":\"fnv1a64\","
        "\"checksum\":\"%016I64X\",\"feature_profile\":\"mt5-native70\","
        "\"tick_features\":\"bar-bounded\",\"signature\":\"%s\"}\r\n",
        fileName, symbol, EnumToString(InpExportTimeframe),
        TimeToString(firstWritten, TIME_DATE | TIME_SECONDS),
        TimeToString(lastWritten, TIME_DATE | TIME_SECONDS),
        TimeToString(chunkStart, TIME_DATE | TIME_SECONDS),
        TimeToString(chunkEnd, TIME_DATE | TIME_SECONDS), rows, fileBytes,
        checksum, signature
    );
}

void RemoveStaleArtifact(const string path)
{
    if(!FileIsExist(path))
        return;
    ulong bytes = 0;
    if(!TryFileBytes(path, bytes) || !FileDelete(path))
    {
        g_sizeScanFailed = true;
        PrintFormat("[TRAIN-EXPORT] cannot remove stale artifact %s", path);
        return;
    }
    if(g_datasetBytes >= bytes)
        g_datasetBytes -= bytes;
    else
        g_sizeScanFailed = true;
}

bool RecoverCompletedChunk(const string finalPath,
                           const string donePath,
                           const string prefix,
                           const string symbol,
                           const datetime chunkStart,
                           const datetime chunkEnd,
                           const string signature,
                           const string legacySignature)
{
    string doneTempPath = donePath + ".tmp";
    if(FileIsExist(doneTempPath))
    {
        string metadata = ReadWholeFile(doneTempPath);
        ulong csvHash = 0;
        ulong csvBytes = 0;
        int csvLines = 0;
        if(metadata != "" && MetadataMatchesCsv(metadata, finalPath, signature,
                                                legacySignature, chunkStart, chunkEnd,
                                                csvHash, csvBytes, csvLines))
        {
            if(FileMove(doneTempPath, 0, donePath, FILE_REWRITE))
            {
                PrintFormat("[TRAIN-EXPORT] resume recover %s source=pending_metadata", finalPath);
                return true;
            }
            PrintFormat("[TRAIN-EXPORT] metadata recovery publish failed %s err=%d",
                        donePath, GetLastError());
            return false;
        }
        PrintFormat("[TRAIN-EXPORT] preserving invalid pending metadata %s", doneTempPath);
        return false;
    }

    ulong hash = 0;
    ulong bytes = 0;
    int rows = 0;
    datetime firstWritten = 0;
    datetime lastWritten = 0;
    if(!ValidateExportedCsv(finalPath, symbol, chunkStart, chunkEnd,
                            hash, bytes, rows, firstWritten, lastWritten))
    {
        PrintFormat("[TRAIN-EXPORT] preserving unverified existing output %s", finalPath);
        return false;
    }

    string metadata = BuildChunkMetadata(prefix + ".csv", symbol, firstWritten,
                                         lastWritten, chunkStart, chunkEnd, rows,
                                         bytes, hash, signature);
    if((ulong)StringLen(metadata) > RemainingDatasetBytes())
    {
        g_budgetLimited = true;
        return false;
    }
    int handle = FileOpen(doneTempPath, FILE_WRITE | FILE_TXT | FILE_ANSI);
    if(handle == INVALID_HANDLE || !FileWriteString(handle, metadata))
    {
        if(handle != INVALID_HANDLE)
            FileClose(handle);
        FileDelete(doneTempPath);
        return false;
    }
    FileClose(handle);
    ulong metadataBytes = 0;
    if(!TryFileBytes(doneTempPath, metadataBytes))
    {
        FileDelete(doneTempPath);
        return false;
    }
    g_datasetBytes += metadataBytes;
    if(!FileMove(doneTempPath, 0, donePath, FILE_REWRITE))
    {
        PrintFormat("[TRAIN-EXPORT] recovered metadata publish failed %s err=%d",
                    donePath, GetLastError());
        return false;
    }
    PrintFormat("[TRAIN-EXPORT] resume recover %s source=validated_csv", finalPath);
    return true;
}

void AddRunChunk(const string fileName, const string symbol, const int rows, const ulong bytes)
{
    string entry = StringFormat(
        "{\"file\":\"%s\",\"symbol\":\"%s\",\"rows\":%d,\"bytes\":%I64u}",
        fileName, symbol, rows, bytes
    );
    if(g_runChunkCount > 0)
        g_runChunks += ",";
    g_runChunks += entry;
    g_runChunkCount++;
}

bool WaitForRates(const string symbol,
                  const datetime from,
                  const datetime to,
                  MqlRates &rates[])
{
    ArrayResize(rates, 0);
    ResetLastError();
    int copied = CopyRates(symbol, InpExportTimeframe, from, to, rates);
    if(copied > 0)
        return true;

    int error = GetLastError();
    ulong deadline = GetTickCount64() + (ulong)InpHistoryWaitMs;
    while((error == 4401 || error == 4402 ||
           !TerminalInfoInteger(TERMINAL_CONNECTED)) && GetTickCount64() < deadline)
    {
        Sleep(250);
        ResetLastError();
        copied = CopyRates(symbol, InpExportTimeframe, from, to, rates);
        if(copied > 0)
            return true;
        error = GetLastError();
    }

    PrintFormat("[TRAIN-EXPORT] history unavailable %s %s..%s copied=%d err=%d",
                symbol, TimeToString(from), TimeToString(to), copied, error);
    return false;
}

bool ExportChunk(const string symbol,
                 const datetime chunkStart,
                 const datetime chunkEnd,
                 const datetime toDate,
                 const string signature,
                 const string legacySignature)
{
    string prefix = SafeFilePart(symbol) + "_" + EnumToString(InpExportTimeframe) + "_" +
                    DatePart(chunkStart) + "_" + DatePart(chunkEnd);
    string finalPath = InpOutputDir + "\\" + prefix + ".csv";
    string tempPath = finalPath + ".tmp";
    string donePath = finalPath + ".done.json";
    string doneTempPath = donePath + ".tmp";

    if(CompletedChunkMatches(donePath, signature, legacySignature, chunkStart, chunkEnd))
    {
        PrintFormat("[TRAIN-EXPORT] resume skip %s", prefix);
        return true;
    }
    if(FileIsExist(finalPath))
    {
        if(!FileIsExist(donePath) &&
           RecoverCompletedChunk(finalPath, donePath, prefix, symbol, chunkStart,
                                 chunkEnd, signature, legacySignature))
            return true;
        PrintFormat("[TRAIN-EXPORT] preserving unverified existing output %s", prefix);
        return false;
    }
    RemoveStaleArtifact(tempPath);
    RemoveStaleArtifact(doneTempPath);
    if(g_sizeScanFailed)
        return false;

    int warmupSeconds = InpWarmupBars * (int)PeriodSeconds(InpExportTimeframe);
    datetime copyStart = chunkStart - warmupSeconds;
    MqlRates rates[];
    ArraySetAsSeries(rates, false);
    int copied = 0;
    if(!WaitForRates(symbol, copyStart, chunkEnd, rates))
        return false;
    copied = ArraySize(rates);
    datetime currentBarStart = 0;
    if(InpToDate == 0)
    {
        int periodSeconds = (int)PeriodSeconds(InpExportTimeframe);
        currentBarStart = TimeCurrent() - TimeCurrent() % periodSeconds;
    }

    string header = BuildCSVHeader() + "\r\n";
    if((ulong)StringLen(header) > RemainingDatasetBytes())
    {
        g_budgetLimited = true;
        return false;
    }
    int handle = FileOpen(tempPath, FILE_WRITE | FILE_TXT | FILE_ANSI);
    if(handle == INVALID_HANDLE)
    {
        PrintFormat("[TRAIN-EXPORT] cannot open %s err=%d", tempPath, GetLastError());
        return false;
    }

    if(!FileWriteString(handle, header))
    {
        FileClose(handle);
        FileDelete(tempPath);
        PrintFormat("[TRAIN-EXPORT] header write failed %s err=%d", tempPath, GetLastError());
        return false;
    }
    ulong chunkBytes = (ulong)StringLen(header);
    g_datasetBytes += chunkBytes;
    ulong checksum = HashText(header, 14695981039346656037);
    int rows = 0;
    int skippedRows = 0;
    int windowRates = 0;
    datetime firstWritten = 0;
    datetime lastWritten = 0;
    datetime cachedTickDay = 0;
    bool cachedTickDayReady = false;
    MqlTick dayTicks[];
    int digits = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
    int familyId = FamilyIdForSymbol(symbol);
    int assetClass = AssetClassForSymbol(symbol);

    for(int i = 0; i < copied; i++)
    {
        if(rates[i].time < chunkStart || rates[i].time > toDate ||
           (currentBarStart > 0 && rates[i].time >= currentBarStart))
            continue;
        windowRates++;

        string row = StringFormat(
            "%s,%s,%s,%s,%s,%s,%s,%I64d,%d",
            symbol, EnumToString(InpExportTimeframe),
            TimeToString(rates[i].time, TIME_DATE | TIME_SECONDS),
            DoubleToString(rates[i].open, digits), DoubleToString(rates[i].high, digits),
            DoubleToString(rates[i].low, digits), DoubleToString(rates[i].close, digits),
            (long)rates[i].tick_volume, (int)rates[i].spread
        );
        datetime tickDay = rates[i].time - rates[i].time % 86400;
        if(tickDay != cachedTickDay)
        {
            cachedTickDay = tickDay;
            cachedTickDayReady = false;
            ArrayResize(dayTicks, 0);
            long dayFromMs = ((long)tickDay - (long)PeriodSeconds(InpExportTimeframe)) * 1000;
            long dayToMs = ((long)tickDay + 86400) * 1000 - 1;
            if(InpToDate == 0 && tickDay == currentBarStart - currentBarStart % 86400)
                dayToMs = (long)currentBarStart * 1000 - 1;
            cachedTickDayReady = CAIFeatureVectorBuilder::CopyTicksRangeReady(
                symbol, dayTicks, dayFromMs, dayToMs
            ) > 0;
        }

        int shift = iBarShift(symbol, InpExportTimeframe, rates[i].time, false);
        double features[];
        bool ticksReady = false;
        bool rowReady = (shift >= 1 && rates[i].spread >= 0 && cachedTickDayReady);
        if(rowReady)
            rowReady = CAIFeatureVectorBuilder::BuildNNFeatureVectorAtTimeFromTicks(
                symbol, InpExportTimeframe, features, shift,
                (long)rates[i].time * 1000, dayTicks, ticksReady);
        if(rowReady)
            rowReady = (ticksReady && ArraySize(features) == FEATURE_VECTOR_SIZE);
        if(!rowReady)
        {
            if(chunkEnd > TimeCurrent())
                PrintFormat("[TRAIN-EXPORT] native row unavailable %s time=%s shift=%d spread=%d ticks=%d built=%d ready=%d size=%d",
                            symbol, TimeToString(rates[i].time), shift, (int)rates[i].spread,
                            cachedTickDayReady, ticksReady, rowReady, ArraySize(features));
            skippedRows++;
            continue;
        }

        for(int feature = 0; feature < FEATURE_VECTOR_SIZE; feature++)
            row += StringFormat(",%.10f", features[feature]);
        row += StringFormat(",%d,%d", familyId, assetClass);
        string line = row + "\r\n";
        ulong lineBytes = (ulong)StringLen(line);
        if(lineBytes > RemainingDatasetBytes())
        {
            g_budgetLimited = true;
            break;
        }

        if(!FileWriteString(handle, line))
        {
            FileClose(handle);
            FileDelete(tempPath);
            g_datasetBytes -= chunkBytes;
            PrintFormat("[TRAIN-EXPORT] row write failed %s err=%d", tempPath, GetLastError());
            return false;
        }
        checksum = HashText(line, checksum);
        g_datasetBytes += lineBytes;
        chunkBytes += lineBytes;
        rows++;
        if(firstWritten == 0)
            firstWritten = rates[i].time;
        lastWritten = rates[i].time;
    }

    FileClose(handle);
    PrintFormat("[TRAIN-EXPORT] rate window %s copied=%d window=%d array=%d first=%s last=%s requested=%s..%s",
                symbol, copied, windowRates, ArraySize(rates),
                copied > 0 ? TimeToString(rates[0].time) : "none",
                copied > 0 ? TimeToString(rates[copied - 1].time) : "none",
                TimeToString(copyStart), TimeToString(chunkEnd));
    if(rows == 0 || skippedRows > 0 || g_budgetLimited)
    {
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        PrintFormat("[TRAIN-EXPORT] incomplete native rows %s %s..%s rows=%d skipped=%d",
                    symbol, TimeToString(chunkStart), TimeToString(chunkEnd), rows, skippedRows);
        return false;
    }

    ulong fileBytes = 0;
    if(!TryFileBytes(tempPath, fileBytes))
    {
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        return false;
    }
    string metadata = BuildChunkMetadata(prefix + ".csv", symbol, firstWritten,
                                         lastWritten, chunkStart, chunkEnd, rows,
                                         fileBytes, checksum, signature);
    if((ulong)StringLen(metadata) > RemainingDatasetBytes())
    {
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        g_budgetLimited = true;
        return false;
    }

    int doneHandle = FileOpen(doneTempPath, FILE_WRITE | FILE_TXT | FILE_ANSI);
    if(doneHandle == INVALID_HANDLE || !FileWriteString(doneHandle, metadata))
    {
        if(doneHandle != INVALID_HANDLE)
            FileClose(doneHandle);
        FileDelete(doneTempPath);
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        PrintFormat("[TRAIN-EXPORT] completion metadata staging failed %s", doneTempPath);
        return false;
    }
    FileClose(doneHandle);
    ulong metadataBytes = 0;
    if(!TryFileBytes(doneTempPath, metadataBytes))
    {
        FileDelete(doneTempPath);
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        return false;
    }
    g_datasetBytes += metadataBytes;

    if(!FileMove(tempPath, 0, finalPath, FILE_REWRITE))
    {
        FileDelete(doneTempPath);
        FileDelete(tempPath);
        g_datasetBytes -= chunkBytes;
        g_datasetBytes -= metadataBytes;
        PrintFormat("[TRAIN-EXPORT] atomic publish failed %s err=%d", finalPath, GetLastError());
        return false;
    }
    if(!FileMove(doneTempPath, 0, donePath, FILE_REWRITE))
    {
        PrintFormat("[TRAIN-EXPORT] completion metadata publish pending %s err=%d",
                    donePath, GetLastError());
        return false;
    }

    AddRunChunk(prefix + ".csv", symbol, rows, fileBytes);
    PrintFormat("[TRAIN-EXPORT] chunk %s rows=%d bytes=%I64u checksum=%016I64X",
                prefix, rows, fileBytes, checksum);
    return true;
}

string BuildSymbolJson(const string &values[])
{
    string json = "";
    for(int i = 0; i < ArraySize(values); i++)
    {
        if(i > 0)
            json += ",";
        string value = values[i];
        StringReplace(value, "\\", "\\\\");
        StringReplace(value, "\"", "\\\"");
        json += "\"" + value + "\"";
    }
    return json;
}

void WriteManifest(const string status, const datetime toDate)
{
    string path = InpOutputDir + "\\manifest.json";
    string tempPath = path + ".tmp";
    ulong previousManifestBytes = 0;
    ulong previousTempBytes = 0;
    if((FileIsExist(path) && !TryFileBytes(path, previousManifestBytes)) ||
       (FileIsExist(tempPath) && !TryFileBytes(tempPath, previousTempBytes)))
        return;
    if(previousManifestBytes + previousTempBytes > g_datasetBytes)
        return;
    int handle = FileOpen(tempPath, FILE_WRITE | FILE_TXT | FILE_ANSI);
    if(handle == INVALID_HANDLE)
        return;
    ulong baseBytes = g_datasetBytes - previousManifestBytes - previousTempBytes;
    ulong reportedBytes = baseBytes;
    string manifest = "";
    for(int attempt = 0; attempt < 3; attempt++)
    {
        manifest = StringFormat(
            "{\"schema_version\":1,\"status\":\"%s\",\"feature_profile\":\"mt5-native70\","
            "\"sequence_length\":60,\"feature_count\":70,\"symbols_requested\":[%s],"
            "\"symbols_missing\":[%s],\"symbols_without_rows\":[%s],"
            "\"symbols_incomplete\":[%s],\"budget_limited\":%s,\"max_dataset_bytes\":%I64u,"
            "\"dataset_bytes\":%I64u,\"from_date\":\"%s\",\"to_date\":\"%s\","
            "\"chunk_days\":%d,\"chunks_this_run\":[%s]}\r\n",
            status, BuildSymbolJson(g_requestedSymbols), BuildSymbolJson(g_missingSymbols),
            BuildSymbolJson(g_noRowSymbols), BuildSymbolJson(g_incompleteSymbols),
            g_budgetLimited ? "true" : "false",
            InpMaxDatasetBytes, reportedBytes,
            TimeToString(InpFromDate, TIME_DATE | TIME_SECONDS),
            TimeToString(toDate, TIME_DATE | TIME_SECONDS),
            InpChunkDays, g_runChunks
        );
        ulong manifestBytes = (ulong)StringLen(manifest);
        if(baseBytes > InpMaxDatasetBytes || manifestBytes > InpMaxDatasetBytes - baseBytes)
        {
            FileClose(handle);
            FileDelete(tempPath);
            g_datasetBytes -= previousTempBytes;
            return;
        }
        ulong nextReportedBytes = baseBytes + manifestBytes;
        if(nextReportedBytes == reportedBytes)
            break;
        reportedBytes = nextReportedBytes;
    }
    if(!FileWriteString(handle, manifest))
    {
        FileClose(handle);
        FileDelete(tempPath);
        g_datasetBytes -= previousTempBytes;
        return;
    }
    FileClose(handle);
    if(!FileMove(tempPath, 0, path, FILE_REWRITE))
    {
        FileDelete(tempPath);
        g_datasetBytes -= previousTempBytes;
        return;
    }
    g_datasetBytes -= previousManifestBytes;
    g_datasetBytes -= previousTempBytes;
    ulong manifestBytes = 0;
    if(!TryFileBytes(path, manifestBytes))
        return;
    g_datasetBytes += manifestBytes;
}

bool ExistingChunksFitSchedule(const datetime fromDate,
                              const datetime toDate,
                              const int chunkDays)
{
    string expected[];
    int expectedCount = 0;
    datetime cursor = fromDate;
    while(cursor < toDate)
    {
        datetime end = cursor + (datetime)chunkDays * 86400 - 1;
        if(end >= toDate)
            end = toDate;
        ArrayResize(expected, expectedCount + 1);
        expected[expectedCount] = DatePart(cursor) + "_" + DatePart(end);
        expectedCount++;
        cursor += (datetime)chunkDays * 86400;
    }

    string name = "";
    long searchHandle = FileFindFirst(InpOutputDir + "\\*.csv", name, 0);
    if(searchHandle == INVALID_HANDLE)
        return true;
    do
    {
        string marker = "_" + EnumToString(InpExportTimeframe) + "_";
        int markerAt = StringFind(name, marker);
        if(markerAt < 0)
        {
            PrintFormat("[TRAIN-EXPORT] cannot parse existing chunk schedule %s", name);
            FileFindClose(searchHandle);
            return false;
        }
        string remainder = StringSubstr(name, markerAt + StringLen(marker));
        if(StringLen(remainder) != 21 || StringSubstr(remainder, 17, 4) != ".csv")
        {
            PrintFormat("[TRAIN-EXPORT] cannot parse existing chunk schedule %s", name);
            FileFindClose(searchHandle);
            return false;
        }
        string token = StringSubstr(remainder, 0, 17);
        bool found = false;
        for(int i = 0; i < expectedCount; i++)
        {
            if(expected[i] == token)
            {
                found = true;
                break;
            }
        }
        if(!found)
        {
            PrintFormat("[TRAIN-EXPORT] existing chunk outside declared schedule %s", name);
            FileFindClose(searchHandle);
            return false;
        }
    }
    while(FileFindNext(searchHandle, name));
    FileFindClose(searchHandle);
    return true;
}

datetime ResolveExportToDate()
{
    if(InpToDate > 0)
        return InpToDate;
    datetime now = TimeCurrent();
    datetime chunkSeconds = (datetime)InpChunkDays * 86400;
    if(now <= InpFromDate)
        return InpFromDate + chunkSeconds - 1;
    datetime chunkStart = InpFromDate + ((now - InpFromDate) / chunkSeconds) * chunkSeconds;
    return chunkStart + chunkSeconds - 1;
}

void OnStart()
{
    if(InpMaxDatasetBytes > NATIVE70_HARD_MAX_DATASET_BYTES ||
       InpMaxDatasetBytes <= EXPORT_OVERHEAD_RESERVE || InpChunkDays < 1 ||
       InpWarmupBars < 256 || InpHistoryWaitMs < 1000 ||
       InpHistoryWaitMs > 60000 || InpFromDate <= 0)
    {
        Print("[TRAIN-EXPORT] invalid limits or start date");
        return;
    }
    datetime toDate = ResolveExportToDate();
    if(toDate <= InpFromDate)
    {
        Print("[TRAIN-EXPORT] invalid date window");
        return;
    }
    if(!FolderCreate(InpOutputDir))
    {
        PrintFormat("[TRAIN-EXPORT] cannot create output directory %s", InpOutputDir);
        return;
    }

    g_datasetBytes = DirectoryBytes(InpOutputDir);
    if(g_sizeScanFailed)
    {
        Print("[TRAIN-EXPORT] cannot verify existing dataset byte usage");
        return;
    }
    if(g_datasetBytes > InpMaxDatasetBytes - EXPORT_OVERHEAD_RESERVE)
    {
        PrintFormat("[TRAIN-EXPORT] existing dataset bytes %I64u exceed hard cap", g_datasetBytes);
        return;
    }
    if(!ExistingChunksFitSchedule(InpFromDate, toDate, InpChunkDays))
    {
        Print("[TRAIN-EXPORT] existing chunks fall outside the declared schedule");
        return;
    }

    string rawSymbols[];
    int symbolCount = StringSplit(InpExportSymbols, ',', rawSymbols);
    if(symbolCount < 1)
    {
        Print("[TRAIN-EXPORT] empty symbol universe");
        return;
    }
    ArrayResize(g_requestedSymbols, symbolCount);
    ArrayResize(g_symbolHasRows, symbolCount);
    ArrayResize(g_symbolMissing, symbolCount);
    ArrayResize(g_symbolIncomplete, symbolCount);
    ArrayResize(g_symbolVisited, symbolCount);
    ArrayInitialize(g_symbolHasRows, false);
    ArrayInitialize(g_symbolMissing, false);
    ArrayInitialize(g_symbolIncomplete, false);
    ArrayInitialize(g_symbolVisited, false);
    for(int symbolIndex = 0; symbolIndex < symbolCount; symbolIndex++)
        g_requestedSymbols[symbolIndex] = TrimString(rawSymbols[symbolIndex]);
    int exportedSymbols = 0;
    string signature = StringFormat(
        "v4|%s|%d|%d|%d", EnumToString(InpExportTimeframe),
        FEATURE_VECTOR_SIZE, InpChunkDays, InpWarmupBars
    );
    string legacySignature = StringFormat(
        "v3|%s|%d|%d|%d", EnumToString(InpExportTimeframe),
        FEATURE_VECTOR_SIZE, InpChunkDays, InpWarmupBars
    );

    long historyCharts[];
    ArrayResize(historyCharts, symbolCount);
    ArrayInitialize(historyCharts, 0);
    for(int symbolIndex = 0; symbolIndex < symbolCount && !g_budgetLimited; symbolIndex++)
    {
        string symbol = TrimString(rawSymbols[symbolIndex]);
        if(symbol == "")
            continue;
        if(!SymbolSelect(symbol, true))
        {
            g_symbolMissing[symbolIndex] = true;
            ArrayResize(g_missingSymbols, ArraySize(g_missingSymbols) + 1);
            g_missingSymbols[ArraySize(g_missingSymbols) - 1] = symbol;
            PrintFormat("[TRAIN-EXPORT] exact broker symbol unavailable: %s", symbol);
            continue;
        }

        long historyChart = ChartOpen(symbol, InpExportTimeframe);
        if(historyChart <= 0)
        {
            g_symbolVisited[symbolIndex] = true;
            g_symbolIncomplete[symbolIndex] = true;
            PrintFormat("[TRAIN-EXPORT] cannot synchronize chart history %s err=%d", symbol, GetLastError());
            continue;
        }

        historyCharts[symbolIndex] = historyChart;
        g_symbolVisited[symbolIndex] = true;
        exportedSymbols++;
    }

    int chunkSeconds = InpChunkDays * 86400;
    int chunkCount = (int)((toDate - InpFromDate + chunkSeconds - 1) / chunkSeconds);
    for(int chunkIndex = chunkCount - 1; chunkIndex >= 0 && !g_budgetLimited; chunkIndex--)
    {
        for(int symbolIndex = 0; symbolIndex < symbolCount && !g_budgetLimited; symbolIndex++)
        {
            if(historyCharts[symbolIndex] <= 0)
                continue;
            string symbol = TrimString(rawSymbols[symbolIndex]);
            datetime chunkStart = InpFromDate + (datetime)chunkIndex * chunkSeconds;
            datetime chunkEnd = chunkStart + (datetime)chunkSeconds - 1;
            if(chunkEnd >= toDate)
                chunkEnd = toDate;
            string chunkSignature = signature + "|" + symbol + "|" +
                                    TimeToString(chunkStart, TIME_DATE | TIME_MINUTES | TIME_SECONDS) + "|" +
                                    TimeToString(chunkEnd, TIME_DATE | TIME_MINUTES | TIME_SECONDS);
            string legacyChunkSignature = legacySignature + "|" + symbol + "|" +
                                          DatePart(chunkStart) + "|" + DatePart(chunkEnd);
            if(ExportChunk(symbol, chunkStart, chunkEnd, toDate,
                           chunkSignature, legacyChunkSignature))
                g_symbolHasRows[symbolIndex] = true;
            else
                g_symbolIncomplete[symbolIndex] = true;
        }
    }

    for(int symbolIndex = 0; symbolIndex < symbolCount; symbolIndex++)
    {
        long historyChart = historyCharts[symbolIndex];
        if(historyChart > 0)
            ChartClose(historyChart);
    }

    for(int symbolIndex = 0; symbolIndex < symbolCount; symbolIndex++)
    {
        if(g_symbolMissing[symbolIndex])
            continue;
        if(g_budgetLimited && !g_symbolVisited[symbolIndex])
        {
            ArrayResize(g_noRowSymbols, ArraySize(g_noRowSymbols) + 1);
            g_noRowSymbols[ArraySize(g_noRowSymbols) - 1] = g_requestedSymbols[symbolIndex];
            continue;
        }
        if(g_symbolHasRows[symbolIndex])
        {
            if(g_symbolIncomplete[symbolIndex])
            {
                ArrayResize(g_incompleteSymbols, ArraySize(g_incompleteSymbols) + 1);
                g_incompleteSymbols[ArraySize(g_incompleteSymbols) - 1] = g_requestedSymbols[symbolIndex];
            }
            continue;
        }
        ArrayResize(g_noRowSymbols, ArraySize(g_noRowSymbols) + 1);
        g_noRowSymbols[ArraySize(g_noRowSymbols) - 1] = g_requestedSymbols[symbolIndex];
    }
    string status = (ArraySize(g_missingSymbols) == 0 &&
                     ArraySize(g_noRowSymbols) == 0 &&
                     ArraySize(g_incompleteSymbols) == 0 && !g_budgetLimited) ? "complete" : "partial";
    WriteManifest(status, toDate);
    PrintFormat("[TRAIN-EXPORT] finished status=%s available_symbols=%d missing_symbols=%d no_row_symbols=%d bytes=%I64u/%I64u",
                status, exportedSymbols, ArraySize(g_missingSymbols), ArraySize(g_noRowSymbols),
                g_datasetBytes, InpMaxDatasetBytes);
    CIndicatorManager::DestroyInstance();
}

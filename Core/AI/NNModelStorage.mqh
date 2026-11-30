// Helpers for persistent NN model checkpoint storage
#property strict

#ifndef CORE_AI_NN_MODEL_STORAGE_MQH
#define CORE_AI_NN_MODEL_STORAGE_MQH

// Function declarations
string NNModelStorage_SanitizeToken(const string value);
string NNModelStorage_GetTimestamp();
string NNModelStorage_GetBaseName(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5);
string NNModelStorage_GetPrimaryPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5);
string NNModelStorage_GetBackupPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5);
string NNModelStorage_GetTempPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5);
string NNModelStorage_GetArchivePath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int oldVersion);
void NNModelStorage_EnsureFolders();
bool NNModelStorage_CopyBinaryFile(const string sourceFile, const string targetFile);
bool NNModelStorage_FileChecksum(const string filePath, long &sizeOut, uchar &checksumOut);
bool NNModelStorage_PromoteTempToPrimary(const string tempFile, const string primaryFile, const string backupFile);
bool NNModelStorage_RestorePrimaryFromBackup(const string primaryFile, const string backupFile);
bool NNModelStorage_ArchiveOldCheckpoint(const string sourceFile, const string archivePath);

// Function implementations
string NNModelStorage_SanitizeToken(const string value)
{
    string token = value;
    StringReplace(token, ".", "_");
    StringReplace(token, " ", "_");
    StringReplace(token, "/", "_");
    StringReplace(token, "\\", "_");
    StringReplace(token, "-", "_");
    StringReplace(token, ":", "_");
    StringReplace(token, "*", "_");
    StringReplace(token, "?", "_");
    StringReplace(token, "\"", "_");
    StringReplace(token, "<", "_");
    StringReplace(token, ">", "_");
    StringReplace(token, "|", "_");
    return token;
}

string NNModelStorage_GetTimestamp()
{
    MqlDateTime dt;
    TimeToStruct(TimeCurrent(), dt);
    return StringFormat("%04d%02d%02d_%02d%02d%02d",
                        dt.year, dt.mon, dt.day,
                        dt.hour, dt.min, dt.sec);
}

string NNModelStorage_GetBaseName(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5)
{
    string safeSymbol = NNModelStorage_SanitizeToken(symbol);
    string safeTf = IntegerToString((int)timeframe);
    return StringFormat("EAModels\\NN\\%s_%s_v%d", safeSymbol, safeTf, version);
}

string NNModelStorage_GetPrimaryPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5)
{
    return NNModelStorage_GetBaseName(symbol, timeframe, version) + ".bin";
}

string NNModelStorage_GetBackupPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5)
{
    return NNModelStorage_GetBaseName(symbol, timeframe, version) + ".prev.bin";
}

string NNModelStorage_GetTempPath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int version = 5)
{
    return NNModelStorage_GetBaseName(symbol, timeframe, version) + ".tmp";
}

string NNModelStorage_GetArchivePath(const string symbol, const ENUM_TIMEFRAMES timeframe, const int oldVersion)
{
    string safeSymbol = NNModelStorage_SanitizeToken(symbol);
    string safeTf = IntegerToString((int)timeframe);
    string timestamp = NNModelStorage_GetTimestamp();
    return StringFormat("EAModels\\NN\\Archive\\%s_%s_v%d_%s.bin", safeSymbol, safeTf, oldVersion, timestamp);
}

void NNModelStorage_EnsureFolders()
{
    ResetLastError();
    FolderCreate("EAModels", FILE_COMMON);
    ResetLastError();
    FolderCreate("EAModels\\NN", FILE_COMMON);
    ResetLastError();
    FolderCreate("EAModels\\NN\\Archive", FILE_COMMON);
}

bool NNModelStorage_CopyBinaryFile(const string sourceFile, const string targetFile)
{
    int srcHandle = FileOpen(sourceFile, FILE_READ | FILE_BIN | FILE_COMMON);
    if(srcHandle == INVALID_HANDLE)
        return false;

    int dstHandle = FileOpen(targetFile, FILE_WRITE | FILE_BIN | FILE_COMMON);
    if(dstHandle == INVALID_HANDLE)
    {
        FileClose(srcHandle);
        return false;
    }

    uchar buffer[];
    ArrayResize(buffer, 4096);

    while(!FileIsEnding(srcHandle))
    {
        uint bytesRead = FileReadArray(srcHandle, buffer, 0, 4096);
        if(bytesRead <= 0)
            break;

        if(FileWriteArray(dstHandle, buffer, 0, (int)bytesRead) < bytesRead)
        {
            FileClose(srcHandle);
            FileClose(dstHandle);
            return false;
        }
    }

    FileClose(dstHandle);
    FileClose(srcHandle);

    // Verify byte count and XOR checksum match after copy
    long srcSize = 0;
    uchar srcChecksum = 0;
    long dstSize = 0;
    uchar dstChecksum = 0;
    if(!NNModelStorage_FileChecksum(sourceFile, srcSize, srcChecksum) ||
       !NNModelStorage_FileChecksum(targetFile, dstSize, dstChecksum))
        return false;

    return (srcSize == dstSize) && (srcChecksum == dstChecksum);
}

bool NNModelStorage_FileChecksum(const string filePath, long &sizeOut, uchar &checksumOut)
{
    int handle = FileOpen(filePath, FILE_READ | FILE_BIN | FILE_COMMON);
    if(handle == INVALID_HANDLE)
        return false;

    sizeOut = (long)FileSize(handle);
    checksumOut = 0;

    uchar buffer[];
    ArrayResize(buffer, 4096);

    while(!FileIsEnding(handle))
    {
        uint bytesRead = FileReadArray(handle, buffer, 0, 4096);
        if(bytesRead <= 0)
            break;

        for(int i = 0; i < (int)bytesRead; i++)
            checksumOut ^= buffer[i];
    }

    FileClose(handle);
    return true;
}

bool NNModelStorage_PromoteTempToPrimary(const string tempFile,
                                         const string primaryFile,
                                         const string backupFile)
{
    long tempSize = 0;
    uchar tempChecksum = 0;
    if(!NNModelStorage_FileChecksum(tempFile, tempSize, tempChecksum) || tempSize <= 0)
        return false;

    if(FileIsExist(primaryFile, FILE_COMMON) &&
       !NNModelStorage_CopyBinaryFile(primaryFile, backupFile))
        return false;

    const string stagedFile = primaryFile + ".promote";
    if(!NNModelStorage_CopyBinaryFile(tempFile, stagedFile))
        return false;

    long stagedSize = 0;
    uchar stagedChecksum = 0;
    if(!NNModelStorage_FileChecksum(stagedFile, stagedSize, stagedChecksum) ||
       stagedSize != tempSize || stagedChecksum != tempChecksum)
    {
        FileDelete(stagedFile, FILE_COMMON);
        return false;
    }

    if(!FileMove(stagedFile, FILE_COMMON, primaryFile, FILE_REWRITE | FILE_COMMON))
    {
        FileDelete(stagedFile, FILE_COMMON);
        return false;
    }
    FileDelete(tempFile, FILE_COMMON);
    return true;
}

bool NNModelStorage_RestorePrimaryFromBackup(const string primaryFile, const string backupFile)
{
    long backupSize = 0;
    uchar backupChecksum = 0;
    if(!NNModelStorage_FileChecksum(backupFile, backupSize, backupChecksum) || backupSize <= 0)
        return false;

    const string stagedFile = primaryFile + ".restore";
    if(!NNModelStorage_CopyBinaryFile(backupFile, stagedFile))
        return false;
    if(!FileMove(stagedFile, FILE_COMMON, primaryFile, FILE_REWRITE | FILE_COMMON))
    {
        FileDelete(stagedFile, FILE_COMMON);
        return false;
    }
    return true;
}

bool NNModelStorage_ArchiveOldCheckpoint(const string sourceFile, const string archivePath)
{
    if(!FileIsExist(sourceFile, FILE_COMMON))
        return false;

    if(!NNModelStorage_CopyBinaryFile(sourceFile, archivePath))
        return false;

    if(!FileDelete(sourceFile, FILE_COMMON))
        return false;
    return true;
}

#endif // CORE_AI_NN_MODEL_STORAGE_MQH

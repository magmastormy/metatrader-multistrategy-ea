// Native70 model/scaler binding for fail-closed ONNX deployment.
#property strict

#ifndef CORE_AI_NATIVE_MODEL_CONTRACT_MQH
#define CORE_AI_NATIVE_MODEL_CONTRACT_MQH

#include "PipelineScaler.mqh"

class CNativeModelContract
{
private:
    string m_reason;
    ulong m_scalerHash;

    bool Fail(const string reason)
    {
        m_reason = reason;
        return false;
    }

    bool ReadField(const int handle, const string key, const string expected)
    {
        if(FileIsEnding(handle))
            return Fail("truncated contract");
        string line = FileReadString(handle);
        StringTrimRight(line);
        StringTrimLeft(line);
        int separator = StringFind(line, "=");
        if(separator <= 0)
            return Fail("malformed contract field");
        if(StringSubstr(line, 0, separator) != key)
            return Fail("unexpected contract field: " + StringSubstr(line, 0, separator));
        if(StringSubstr(line, separator + 1) != expected)
            return Fail("contract mismatch: " + key);
        return true;
    }

    bool ReadHashField(const int handle, const string key, const ulong expected)
    {
        if(FileIsEnding(handle))
            return Fail("truncated contract hash");
        string line = FileReadString(handle);
        StringTrimRight(line);
        StringTrimLeft(line);
        int separator = StringFind(line, "=");
        if(separator <= 0 || StringSubstr(line, 0, separator) != key)
            return Fail("unexpected contract hash field");
        string text = StringSubstr(line, separator + 1);
        if(StringLen(text) != 16)
            return Fail("invalid contract hash width");
        ulong parsed = 0;
        for(int i = 0; i < 16; i++)
        {
            uint character = StringGetCharacter(text, i);
            int digit = -1;
            if(character >= '0' && character <= '9') digit = (int)(character - '0');
            else if(character >= 'A' && character <= 'F') digit = (int)(character - 'A') + 10;
            else if(character >= 'a' && character <= 'f') digit = (int)(character - 'a') + 10;
            if(digit < 0)
                return Fail("invalid contract hash character");
            parsed = parsed * 16 + (ulong)digit;
        }
        if(parsed != expected)
            return Fail("contract hash mismatch: " + key);
        return true;
    }

    bool HashFile(const string path, ulong &hash, uint &size)
    {
        hash = 0xCBF29CE484222325;
        size = 0;
        int handle = FileOpen(path, FILE_READ | FILE_BIN);
        if(handle == INVALID_HANDLE)
            return Fail("cannot open scaler binary");
        ulong fileSize = FileSize(handle);
        if(fileSize <= 0 || fileSize > 2147483647)
        {
            FileClose(handle);
            return Fail("invalid scaler binary size");
        }
        uchar bytes[];
        ArrayResize(bytes, (int)fileSize);
        uint read = FileReadArray(handle, bytes, 0, (int)fileSize);
        FileClose(handle);
        if(read != (uint)fileSize)
            return Fail("incomplete scaler binary read");
        size = read;
        hash = NativeFnv1a64(bytes);
        return true;
    }

public:
    CNativeModelContract() { m_reason = ""; m_scalerHash = 0; }

    string GetReason() const { return m_reason; }
    ulong GetScalerHash() const { return m_scalerHash; }

    bool Load(const uchar &modelBuffer[],
              const ulong modelHash,
              const string scalerPath,
              const string contractPath)
    {
        m_reason = "";
        if(modelHash != NativeFnv1a64(modelBuffer))
            return Fail("model hash does not match the loaded buffer");
        if(ArraySize(modelBuffer) <= 0)
            return Fail("model buffer is empty");

        CPipelineScaler scaler;
        if(!scaler.LoadParams(scalerPath, false, FEATURE_VECTOR_SIZE))
            return Fail("native scaler is missing or incompatible");
        ulong scalerHash = 0;
        uint scalerSize = 0;
        if(!HashFile(scalerPath, scalerHash, scalerSize))
            return false;
        m_scalerHash = scalerHash;

        int handle = FileOpen(contractPath, FILE_READ | FILE_TXT | FILE_ANSI);
        if(handle == INVALID_HANDLE)
            return Fail("native model contract is missing");
        bool valid = false;
        if(FileIsEnding(handle))
            valid = Fail("truncated contract");
        else
        {
            string magic = FileReadString(handle);
            StringTrimRight(magic);
            StringTrimLeft(magic);
            valid = (magic == "MT5_NATIVE70_CONTRACT_V1") ? true : Fail("invalid contract magic");
        }
        if(!valid) valid = ReadField(handle, "sequence_length", "60");
        if(!valid) valid = ReadField(handle, "feature_count", "70");
        if(!valid) valid = ReadField(handle, "class_count", "3");
        if(!valid) valid = ReadField(handle, "class_0", "-1");
        if(!valid) valid = ReadField(handle, "class_1", "0");
        if(!valid) valid = ReadField(handle, "class_2", "1");
        if(!valid) valid = ReadField(handle, "feature_profile", "mt5-native70");
        if(!valid) valid = ReadField(handle, "hash_algorithm", "fnv1a64");
        if(!valid) valid = ReadField(handle, "model_bytes", IntegerToString(ArraySize(modelBuffer)));
        if(!valid) valid = ReadHashField(handle, "model_hash", modelHash);
        if(!valid) valid = ReadField(handle, "scaler_bytes", IntegerToString(scalerSize));
        if(!valid) valid = ReadHashField(handle, "scaler_hash", scalerHash);
        if(valid && !FileIsEnding(handle))
            valid = Fail("unexpected trailing contract data");
        FileClose(handle);
        if(!valid)
            return false;
        return true;
    }
};

#endif // CORE_AI_NATIVE_MODEL_CONTRACT_MQH

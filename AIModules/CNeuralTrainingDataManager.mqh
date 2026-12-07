// Manages training examples and barrier buffer for neural network
#ifndef NEURAL_TRAINING_DATA_MANAGER_MQH
#define NEURAL_TRAINING_DATA_MANAGER_MQH

#include "MetaLabeler.mqh"

// ENHANCEMENT: Neural network buffer size constants
#ifndef NN_MAX_TRAINING_EXAMPLES
#define NN_MAX_TRAINING_EXAMPLES 2000
#endif

#ifndef NN_MAX_PERSISTED_SAMPLES
#define NN_MAX_PERSISTED_SAMPLES 300
#endif

struct STrainingExample
{
    double   inputs[FEATURE_VECTOR_SIZE];
    int      labelClass;
    datetime time;
    bool     linkedToTrade;
    string   predictionId;
    double   signalConfidence;
    double   metaInput[ML_INPUT];

    void Reset()
    {
        ArrayInitialize(inputs, 0.0);
        labelClass = 1;
        time = 0;
        linkedToTrade = false;
        predictionId = "";
        signalConfidence = 0.0;
        ArrayInitialize(metaInput, 0.0);
    }

    STrainingExample()
    {
        Reset();
    }
};

struct SBarrierEntry
{
    int      signalClass;
    double   entryPrice;
    double   upperBarrier;
    double   lowerBarrier;
    datetime expiryTime;
    double   featureSnapshot[FEATURE_VECTOR_SIZE];
    int      featureSize;
    int      label;
    bool     resolved;
    string   predictionId;
    bool     linkedToTrade;
    double   signalConfidence;
    double   metaInput[ML_INPUT];
    datetime entryBarTime;

    void Reset()
    {
        signalClass = 0;
        entryPrice = 0.0;
        upperBarrier = 0.0;
        lowerBarrier = 0.0;
        expiryTime = 0;
        ArrayInitialize(featureSnapshot, 0.0);
        featureSize = 0;
        label = 0;
        resolved = false;
        predictionId = "";
        linkedToTrade = false;
        signalConfidence = 0.0;
        ArrayInitialize(metaInput, 0.0);
        entryBarTime = 0;
    }

    SBarrierEntry()
    {
        Reset();
    }
};

#endif // __NEURAL_TRAINING_DATA_MANAGER_MQH__


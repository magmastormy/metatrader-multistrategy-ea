// One authority for risk arithmetic: every risk component (UnifiedRiskManager,
// PositionSizer, PortfolioRiskManager) must price risk on the same denominator.
#ifndef CORE_UTILS_RISK_MATH_MQH
#define CORE_UTILS_RISK_MATH_MQH

class CRiskMath
{
public:
    // Stress-aware denominator: min(balance, equity) when both are positive, the
    // positive one when only it is; 0 when neither is.
    static double GetRiskDenominator()
    {
        double balance = AccountInfoDouble(ACCOUNT_BALANCE);
        double equity  = AccountInfoDouble(ACCOUNT_EQUITY);

        if(balance > 0.0 && equity > 0.0)
            return MathMin(balance, equity);
        else if(balance > 0.0)
            return balance;
        else if(equity > 0.0)
            return equity;

        return 0.0;
    }

};

#endif // CORE_UTILS_RISK_MATH_MQH
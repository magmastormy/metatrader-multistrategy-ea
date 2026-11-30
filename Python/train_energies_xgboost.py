from __future__ import annotations

import argparse

from train_common import ASSET_CLASS_IDS, ASSET_CLASS_NAMES, load_split_with_label_ends, report_trained_model, save_train_meta


ASSET_CLASS_NAME = "energies"
ASSET_CLASS_ID = ASSET_CLASS_IDS[ASSET_CLASS_NAME]


def main() -> None:
    parser = argparse.ArgumentParser(description="Train XGBoost model for Energy commodities (WTI, Brent, NG).")
    parser.add_argument("--csv", required=True)
    parser.add_argument("--output", default=None)
    parser.add_argument("--seq-len", type=int, default=60)
    parser.add_argument("--k", type=float, default=1.5)
    parser.add_argument("--vert", type=int, default=20)
    args = parser.parse_args()

    try:
        import xgboost as xgb
    except ImportError as exc:
        raise SystemExit("xgboost is required for train_energies_xgboost.py") from exc

    X_tr, X_va, X_te, y_tr, y_va, y_te, ts_tr, ts_va, ts_te, label_end_tr, _label_end_va, _label_end_te, metadata = load_split_with_label_ends(
        args.csv,
        seq_len=args.seq_len,
        k=args.k,
        vert=args.vert,
        asset_class=ASSET_CLASS_ID,
    )

    # Energies: volatility breakout with higher learning rate for faster adaptation
    model = xgb.XGBClassifier(
        n_estimators=500,
        learning_rate=0.03,
        max_depth=6,
        subsample=0.8,
        colsample_bytree=0.7,
        objective="multi:softprob",
        num_class=3,
        eval_metric="mlogloss",
        early_stopping_rounds=50,
        verbosity=0,
    )
    model.fit(X_tr, y_tr, eval_set=[(X_va, y_va)], verbose=False)

    pkl_output = args.output or f"{ASSET_CLASS_NAME}_xgboost.pkl"
    report_trained_model(model, X_te, y_te, pkl_output,
                         f"energies_xgboost asset_class={ASSET_CLASS_NAME}({ASSET_CLASS_ID})",
                         metadata)
    save_train_meta(pkl_output, ts_tr, ts_va, train_label_end=label_end_tr, seq_len=args.seq_len, k=args.k, vert=args.vert, asset_class=ASSET_CLASS_ID)


if __name__ == "__main__":
    main()

from __future__ import annotations

import argparse
from pathlib import Path

from train_common import export_onnx, load_split_with_label_ends, report_trained_model, save_train_meta


def main() -> None:
    parser = argparse.ArgumentParser(description="Train an XGBoost ensemble member for MT5.")
    parser.add_argument("--csv", required=True)
    parser.add_argument("--output", default="xgboost_model.onnx")
    parser.add_argument("--pkl-output", default=None)
    parser.add_argument("--seq-len", type=int, default=60)
    parser.add_argument("--k", type=float, default=1.5)
    parser.add_argument("--vert", type=int, default=20)
    args = parser.parse_args()

    try:
        import xgboost as xgb
    except ImportError as exc:  # pragma: no cover
        raise SystemExit("xgboost is required for train_xgboost.py") from exc

    X_tr, X_va, X_te, y_tr, y_va, y_te, ts_tr, ts_va, ts_te, label_end_tr, _label_end_va, _label_end_te, metadata = load_split_with_label_ends(
        args.csv, seq_len=args.seq_len, k=args.k, vert=args.vert
    )

    model = xgb.XGBClassifier(
        objective="multi:softprob",
        num_class=3,
        learning_rate=0.03,
        max_depth=6,
        n_estimators=1000,
        subsample=0.8,
        colsample_bytree=0.7,
        reg_alpha=0.1,
        reg_lambda=0.1,
        min_child_weight=50,
        early_stopping_rounds=50,
    )
    model.fit(
        X_tr,
        y_tr,
        eval_set=[(X_va, y_va)],
        verbose=100,
    )

    pkl_output = args.pkl_output or str(Path(args.output).with_suffix(".pkl"))
    report_trained_model(model, X_te, y_te, pkl_output, "xgboost", metadata)
    save_train_meta(pkl_output, ts_tr, ts_va, train_label_end=label_end_tr, seq_len=args.seq_len, k=args.k, vert=args.vert)

    exported = export_onnx(
        "xgboost",
        model,
        args.output,
        X_tr.shape[1],
        "xgboost_trading",
    )
    if exported:
        save_train_meta(args.output, ts_tr, ts_va, train_label_end=label_end_tr, seq_len=args.seq_len, k=args.k, vert=args.vert)


if __name__ == "__main__":
    main()

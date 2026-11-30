"""Fail-closed pickle loading for locally stored model files."""

from __future__ import annotations

import pickle
from typing import Any

_ALLOWED_GLOBALS = {
    "numpy._core.multiarray:scalar",
    "numpy.core.multiarray:scalar",
    "numpy._core.multiarray:_reconstruct",
    "numpy.core.multiarray:_reconstruct",
    "numpy._core.numeric:_frombuffer",
    "numpy.core.numeric:_frombuffer",
    "numpy:dtype",
    "numpy:ndarray",
    "sklearn.preprocessing._data:StandardScaler",
    "sklearn.preprocessing.data:StandardScaler",
    "sklearn.preprocessing._label:LabelEncoder",
    "sklearn.linear_model._ridge:Ridge",
    "sklearn.linear_model.ridge:Ridge",
    "sklearn.ensemble._gb:GradientBoostingClassifier",
    "sklearn.ensemble.gradient_boosting:GradientBoostingClassifier",
    "lightgbm.sklearn:LGBMClassifier",
    "lightgbm.sklearn:LGBMRegressor",
    "lightgbm.basic:Booster",
    "xgboost.sklearn:XGBClassifier",
    "xgboost.sklearn:XGBRegressor",
    "xgboost.core:Booster",
    "catboost.core:CatBoostClassifier",
    "catboost.core:CatBoostRegressor",
    "collections:defaultdict",
    "collections:OrderedDict",
    "copyreg:_reconstructor",
    "copyreg:__newobj__",
    "copy_reg:_reconstructor",
}


class SafeUnpickler(pickle.Unpickler):
    def find_class(self, module: str, name: str) -> Any:
        key = f"{module}:{name}"
        if key not in _ALLOWED_GLOBALS:
            raise pickle.UnpicklingError(f"Blocked unpickle global: {key}")
        return super().find_class(module, name)


def safe_pickle_load(path: str) -> Any:
    """Load only explicitly supported scientific-model globals."""
    with open(path, "rb") as handle:
        return SafeUnpickler(handle).load()

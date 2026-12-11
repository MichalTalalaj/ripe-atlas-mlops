"""Model builders. To add a model: write a builder below, register it in BUILDERS, add its params to params.yaml."""
from catboost import CatBoostClassifier
from sklearn.impute import SimpleImputer
from sklearn.linear_model import LogisticRegression
from sklearn.pipeline import make_pipeline
from sklearn.preprocessing import StandardScaler


def build_catboost(p: dict):
    # allow_writing_files=False: no catboost_info/ folder in the repo
    return CatBoostClassifier(**p, verbose=0, allow_writing_files=False)


def build_logreg(p: dict):
    # Linear baseline; needs missing values filled and features scaled
    return make_pipeline(SimpleImputer(strategy="median"), StandardScaler(), LogisticRegression(**p))


BUILDERS = {
    "catboost": build_catboost,
    "logreg": build_logreg,
}


def build_model(cfg: dict):
    name = cfg["name"]
    if name not in BUILDERS:
        raise ValueError(f"Unknown model '{name}'. Available: {sorted(BUILDERS)}")
    return BUILDERS[name](cfg.get(name, {}))

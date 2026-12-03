# Recognition model setup

sight64 recognises pieces with ChessQ V6 models from
[ChessQueries](https://github.com/JSeytre/chessqueries). They are **not
bundled** because they are licensed under **PolyForm Noncommercial 1.0.0**
(Required Notice: Copyright (c) 2026 the chessqueries authors).

## Personal, noncommercial use

```bash
scripts/fetch_models.sh --accept-noncommercial-license
```

This downloads both official Core ML packages at pinned revisions, verifies
their SHA-256 against the release manifests, and saves the license files
next to them in `models/`. The Xcode project bundles whatever is in
`models/`; the macOS tools and tests find it automatically. Core ML compiles
`.mlpackage` files on first use and caches the result.

## Without the models

Board detection, rectification, change detection, manual correction,
Stockfish analysis and speech all work. Reading a position from a photo
needs a recognition model.

## Commercial builds

Train sight64's own square classifier on CC BY 4.0 ChessReD and your own
opt-in images (`vision-research/training/train_square_classifier.py`),
export with `vision-research/conversion/export_coreml.py`, and evaluate it
the same way as ChessQ before shipping. Or obtain permission from the
ChessQueries authors.

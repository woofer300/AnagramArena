# Offline boards

From the project root, run `python3 Scripts/generate_boards.py` after changing
the vocabulary or scoring. Keep `POINTS` in the script and the Swift scoring
table in sync for playable lengths. Commit both `Resources/boards_*.csv` files with the change.
`python3 Scripts/generate_boards.py --check` recomputes and compares the files
without modifying them. Both commands use only the Python 3 standard library;
neither runs during an Xcode build.

The generator counts each spelling once per sorted letter key and each
constructible key once per board. The masking list affects display only.
Rows are `points,sortedLetters`, ordered by numeric points then by letters.
Run the Xcode tests to check the Swift solver against the bundled indexes.

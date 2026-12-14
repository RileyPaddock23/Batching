# Batch-size sweep summary

## field_extract

| size | K | runs | calls | prompt tok | completion tok | latency s | pass rate mean [min, max] | fallback rate | items re-run |
|---|---|---|---|---|---|---|---|---|---|
| 5 | 1 | 5 | 5.0 | 4454.0 | 72.0 | 1.42 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 5 | 16 | 5 | 1.0 | 1434.0 | 431.0 | 2.63 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 20 | 1 | 5 | 20.0 | 17737.0 | 290.0 | 2.46 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 20 | 16 | 5 | 2.0 | 3504.0 | 1211.0 | 3.99 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 50 | 1 | 5 | 50.0 | 44153.0 | 738.0 | 5.56 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 50 | 16 | 5 | 4.0 | 7499.0 | 3217.0 | 4.47 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |

**Where accuracy starts to fall** (first K whose mean pass rate is below the lowest K=1 run):

- size 5: no K falls below the lowest K=1 run (1.0)
- size 20: no K falls below the lowest K=1 run (1.0)
- size 50: no K falls below the lowest K=1 run (1.0)
- overall: no drop observed at any size

## review_sentiment

| size | K | runs | calls | prompt tok | completion tok | latency s | pass rate mean [min, max] | fallback rate | items re-run |
|---|---|---|---|---|---|---|---|---|---|
| 5 | 1 | 5 | 5.0 | 4257.0 | 21.0 | 3.35 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 5 | 16 | 5 | 1.0 | 1311.0 | 308.0 | 2.38 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 20 | 1 | 5 | 20.0 | 16950.0 | 114.0 | 2.58 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 20 | 16 | 5 | 2.0 | 3056.0 | 875.0 | 3.52 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |
| 50 | 1 | 5 | 50.0 | 42290.0 | 235.0 | 4.44 | 0.988 [0.98, 1.0] | 0.0 | 0.0 |
| 50 | 16 | 5 | 4.0 | 6503.0 | 2241.0 | 3.79 | 1.0 [1.0, 1.0] | 0.0 | 0.0 |

**Where accuracy starts to fall** (first K whose mean pass rate is below the lowest K=1 run):

- size 5: no K falls below the lowest K=1 run (1.0)
- size 20: no K falls below the lowest K=1 run (1.0)
- size 50: no K falls below the lowest K=1 run (0.98)
- overall: no drop observed at any size


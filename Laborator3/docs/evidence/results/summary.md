# Rezultatele măsurătorilor

Generat de `loadgen -summarize` din fișierele `*.json` ale acestui director.

| Rulare | Scenariu | Cache | Algoritm | Cereri | Erori | RPS | p50 ms | p95 ms | p99 ms | HIT | MISS | Cereri la DW / cerere client | Retry | Distribuția pe DW |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 01-healthy-cache-on | 3 replici sănătoase | da | round_robin | 226668 | 0 | 11332.4 | 0.93 | 3.99 | 6.83 | 191295 | 30800 | 0.156 | 10 | dw-1:11803 dw-2:11807 dw-3:11803 |
| 02-healthy-cache-off | 3 replici sănătoase | nu | round_robin | 165880 | 0 | 8292.6 | 1.74 | 3.13 | 4.87 | 0 | 0 | 1.000 | 2 | dw-1:55305 dw-2:55302 dw-3:55305 |
| 03-slow-cache-on | dw-2 lent (+200 ms) | da | round_robin | 58908 | 0 | 2915.5 | 0.15 | 1.99 | 203.08 | 54415 | 3319 | 0.077 | 0 | dw-1:1509 dw-2:1508 dw-3:1508 |
| 04-slow-cache-off | dw-2 lent (+200 ms) | nu | round_robin | 4641 | 0 | 229.8 | 2.02 | 202.96 | 205.34 | 0 | 0 | 1.006 | 0 | dw-1:1557 dw-2:1557 dw-3:1557 |
| 05-slow-cache-off-lc | dw-2 lent (+200 ms), least_conn | nu | least_conn | 121861 | 0 | 6059.6 | 1.54 | 2.49 | 4.74 | 0 | 0 | 1.000 | 1 | dw-1:59947 dw-2:588 dw-3:61357 |
| 06-down-cache-on | dw-2 oprit (docker stop) la începutul rulării | da | round_robin | 232845 | 0 | 11626.4 | 0.95 | 3.79 | 6.12 | 197430 | 30723 | 0.152 | 14 | dw-1:17724 dw-2:6 dw-3:17729 |
| 07-down-cache-off | dw-2 oprit (docker stop) | nu | round_robin | 164254 | 0 | 8211.9 | 1.77 | 3.17 | 4.75 | 0 | 0 | 1.000 | 3 | dw-1:82145 dw-2:0 dw-3:82142 |
| 08-redis-down | Redis oprit: proxy fără cache (degradat) | da | round_robin | 194506 | 0 | 9723.9 | 1.49 | 2.58 | 3.87 | 0 | 0 | 1.000 | 5 | dw-1:64848 dw-2:64847 dw-3:64846 |
| 09-healthy-cache-on-uniform | 3 replici sănătoase, 500 de angajați, acces uniform | da | round_robin | 293408 | 0 | 14667.5 | 0.85 | 2.51 | 6.71 | 279797 | 7685 | 0.046 | 0 | dw-1:4547 dw-2:4547 dw-3:4547 |

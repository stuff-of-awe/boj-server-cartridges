-- SPDX-License-Identifier: MPL-2.0
-- Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
--
-- Prints ../ffi/decision_table.txt from the proved table. The Zig tests read it.
--   idris2 --exec main Table.idr > ../ffi/decision_table.txt

module Table

import LocalFilesMcp.Permission

%default total

bit : Bool -> String
bit b = if b then "1" else "0"

both : List Bool
both = [False, True]

row : (c, n, u, i, p : Bool) -> String
row c n u i p = concat [bit c, bit n, bit u, bit i, bit p, " ", show (toInt (decide c n u i p))]

main : IO ()
main = traverse_ putStrLn [ row c n u i p | c <- both, n <- both, u <- both, i <- both, p <- both ]

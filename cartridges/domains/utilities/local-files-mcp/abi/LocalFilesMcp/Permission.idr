-- SPDX-License-Identifier: MPL-2.0
-- Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
--
-- LocalFilesMcp.Permission: when may local-files-mcp open a file or folder?
--
-- This proves the decision table below. It does not prove the Zig code. Table.idr
-- prints the whole table, and the Zig tests compare all 32 rows with it.

module LocalFilesMcp.Permission

%default total

public export
data Decision = Open | Off | UnknownFolder | Protected | Outside | NotPlain

||| The number the Zig side uses for the same decision.
public export
toInt : Decision -> Int
toInt Open          = 0
toInt Off           = 1
toInt UnknownFolder = 2
toInt Protected     = 3
toInt Outside       = 4
toInt NotPlain      = 5

||| configured:  the operator has named at least one folder
||| named:       the folder asked for is one of them
||| unprotected: no part of the path is on the list of secrets
||| inside:      reached without leaving the folder or following a link
||| plain:       a folder, or an ordinary file with one name, as asked
public export
decide : (configured, named, unprotected, inside, plain : Bool) -> Decision
decide False _     _     _     _     = Off
decide True  False _     _     _     = UnknownFolder
decide True  True  False _     _     = Protected
decide True  True  True  False _     = Outside
decide True  True  True  True  False = NotPlain
decide True  True  True  True  True  = Open

||| Off until a folder is named, whatever else holds.
export
offByDefault : (n, u, i, p : Bool) -> decide False n u i p = Off
offByDefault _ _ _ _ = Refl

||| A protected name is never opened, whatever else holds.
export
protectedStaysShut : (c, n, i, p : Bool) -> Not (decide c n False i p = Open)
protectedStaysShut False _     _ _ Refl impossible
protectedStaysShut True  False _ _ Refl impossible
protectedStaysShut True  True  _ _ Refl impossible

||| If the answer is Open, then all five facts held.
export
openNeedsAll : (c, n, u, i, p : Bool) -> decide c n u i p = Open ->
               (c = True, n = True, u = True, i = True, p = True)
openNeedsAll True  True  True  True  True  Refl = (Refl, Refl, Refl, Refl, Refl)
openNeedsAll False _     _     _     _     Refl impossible
openNeedsAll True  False _     _     _     Refl impossible
openNeedsAll True  True  False _     _     Refl impossible
openNeedsAll True  True  True  False _     Refl impossible
openNeedsAll True  True  True  True  False Refl impossible

||| And all five facts are enough: a permitted read is not refused.
export
allIsEnough : decide True True True True True = Open
allIsEnough = Refl

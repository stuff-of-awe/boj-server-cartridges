-- SPDX-License-Identifier: MPL-2.0
-- Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
||| GlassworkMcp.SafeGlasswork: verified invariants for the Cytoville
||| Glasswork creative-exchange cartridge.
|||
||| Cartridge: glasswork-mcp
|||
||| Invariants carried here:
|||   - Every manipulation value is a Ratio in 0..1 (per-mille encoding
|||     at the C-ABI boundary, so bounds are decidable integers).
|||   - Scope is explicit: a command names All facilities or exactly
|||     one Facility, never an implied subset.
|||   - WCAG levels are ordered: passing AAA implies passing AA implies
|||     passing the graphics level.
|||   - Receipts chain: each receipt commits to its predecessor, so a
|||     log with a gap cannot typecheck as a complete history.
module GlassworkMcp.SafeGlasswork

import Data.Nat

%default total

-- ═══════════════════════════════════════════════════════════════════════
-- Facilities and scope
-- ═══════════════════════════════════════════════════════════════════════

||| The eleven Cytoville facilities, in location-data order.
public export
data Facility
  = SolarPlant
  | CycleRegistry
  | BacterivoreAgency
  | RibosomeUniversity
  | CellInterior
  | GolgiBoutique
  | DetritusCorp
  | LabourExchange
  | QuorumRift
  | GymAndSpa
  | PhagosomeDiner

||| C-ABI encoding for facilities.
public export
facilityToInt : Facility -> Int
facilityToInt SolarPlant         = 0
facilityToInt CycleRegistry      = 1
facilityToInt BacterivoreAgency  = 2
facilityToInt RibosomeUniversity = 3
facilityToInt CellInterior       = 4
facilityToInt GolgiBoutique      = 5
facilityToInt DetritusCorp       = 6
facilityToInt LabourExchange     = 7
facilityToInt QuorumRift         = 8
facilityToInt GymAndSpa          = 9
facilityToInt PhagosomeDiner     = 10

||| Explicit scope: all facilities, or exactly one.
public export
data Scope = AllFacilities | OneFacility Facility

-- ═══════════════════════════════════════════════════════════════════════
-- Ratio: a manipulation value in 0..1, per-mille at the boundary
-- ═══════════════════════════════════════════════════════════════════════

||| A ratio is a per-mille natural with a proof it does not exceed 1000.
public export
record Ratio where
  constructor MkRatio
  perMille : Nat
  bounded  : LTE perMille 1000

||| Smart constructor: values above 1000 per-mille are refused, not
||| silently clamped, at the verified layer. (mod.js clamps for the
||| exploratory UI; the ABI contract is refusal.)
public export
mkRatio : Nat -> Maybe Ratio
mkRatio n = case isLTE n 1000 of
  Yes prf => Just (MkRatio n prf)
  No _    => Nothing

||| The five granular manipulation parameters.
public export
data Parameter
  = BoundarySharpness
  | ColourContrast
  | PhaseGradientGlow
  | DimnessLift
  | GlassOpacity

public export
parameterToInt : Parameter -> Int
parameterToInt BoundarySharpness = 0
parameterToInt ColourContrast    = 1
parameterToInt PhaseGradientGlow = 2
parameterToInt DimnessLift       = 3
parameterToInt GlassOpacity      = 4

||| One granular command: set one parameter, at one explicit scope.
public export
record Command where
  constructor MkCommand
  parameter : Parameter
  scope     : Scope
  value     : Ratio

-- ═══════════════════════════════════════════════════════════════════════
-- WCAG levels, ordered
-- ═══════════════════════════════════════════════════════════════════════

||| WCAG contrast levels, weakest first. Thresholds are per-cent so the
||| ordering proof is integer arithmetic: 300, 450, 700.
public export
data WcagLevel = Graphics3To1 | AA45To1 | AAA7To1

public export
thresholdPerCent : WcagLevel -> Nat
thresholdPerCent Graphics3To1 = 300
thresholdPerCent AA45To1      = 450
thresholdPerCent AAA7To1      = 700

||| Transitivity of LTE, by induction on both proofs.
public export
lteTrans : LTE n m -> LTE m o -> LTE n o
lteTrans LTEZero _ = LTEZero
lteTrans (LTESucc p) (LTESucc q) = LTESucc (lteTrans p q)

||| Passing a stronger level implies passing a weaker one, given the
||| threshold ordering. Stated as the two step lemmas; transitivity is
||| by composition.
public export
aaaImpliesAA : (ratioPerCent : Nat) ->
               LTE (thresholdPerCent AAA7To1) ratioPerCent ->
               LTE (thresholdPerCent AA45To1) ratioPerCent
aaaImpliesAA _ prf = lteTrans (lteAddRight 450 {m = 250}) prf

public export
aaImpliesGraphics : (ratioPerCent : Nat) ->
                    LTE (thresholdPerCent AA45To1) ratioPerCent ->
                    LTE (thresholdPerCent Graphics3To1) ratioPerCent
aaImpliesGraphics _ prf = lteTrans (lteAddRight 300 {m = 150}) prf

-- ═══════════════════════════════════════════════════════════════════════
-- Receipt chaining
-- ═══════════════════════════════════════════════════════════════════════

||| A receipt commits to its predecessor. Genesis has no predecessor;
||| every later receipt names exactly one. A history is a list built
||| only by consing a receipt onto the history it extends, so gaps are
||| unrepresentable.
public export
data Receipt : Type where
  Genesis : Receipt
  Chained : (prev : Receipt) -> (commandHash : Nat) -> Receipt

public export
data History : Receipt -> Type where
  EmptyHistory : History Genesis
  ExtendHistory : History r -> (h : Nat) -> History (Chained r h)

||| Depth of a history is its command count; undo reduces it by one.
public export
historyDepth : History r -> Nat
historyDepth EmptyHistory        = 0
historyDepth (ExtendHistory h _) = S (historyDepth h)

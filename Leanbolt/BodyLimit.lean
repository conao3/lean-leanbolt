namespace Leanbolt

def exceedsLimit (limit buffered incoming : Nat) : Bool :=
  decide (buffered + incoming > limit)

theorem fits_iff (limit buffered incoming : Nat) :
    exceedsLimit limit buffered incoming = false ↔
      buffered ≤ limit ∧ incoming ≤ limit - buffered := by
  simp only [exceedsLimit, decide_eq_false_iff_not]
  omega

theorem split_limit (limit buffered first second : Nat) :
    exceedsLimit limit buffered (first + second) =
      (exceedsLimit limit buffered first || exceedsLimit limit (buffered + first) second) := by
  apply Bool.eq_iff_iff.mpr
  simp only [exceedsLimit, decide_eq_true_eq, Bool.or_eq_true]
  omega

end Leanbolt

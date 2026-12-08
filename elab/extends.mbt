// Use qualified trait operations; aliases cover the compiler migration period.

///|
#deprecated("Use comparison operators or Compare::compare instead")
#doc(hidden)
pub extend TypeExpr with Compare::{
  lt as op_lt,
  le as op_le,
  ge as op_ge,
  compare,
  gt as op_gt,
}

///|
#deprecated("Use == / != or Eq::equal instead")
#doc(hidden)
pub extend TypeExpr with Eq::{not_equal, equal}

///|
#deprecated("Use Show::to_string or Show::output instead")
#doc(hidden)
pub extend TypeExpr with Show::{to_string, output}

///|
#deprecated("Use == / != or Eq::equal instead")
#doc(hidden)
pub extend PositionExpr with Eq::{not_equal, equal}

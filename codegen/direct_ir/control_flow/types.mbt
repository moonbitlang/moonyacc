///|
/// A structured tree over CFG nodes. Inner Run nodes reference source blocks;
/// outer Run nodes reference the regions containing those blocks. Parser
/// instructions and edge arguments belong to the original block.
pub(all) enum Control {
  Run(Int32, Map[Int32, Transfer])
  Sequence(Array[Control])
  Scope(Int32, Control)
  Loop(Int32, Control)
  Dispatch(Int32, Array[Int32], Control)
  Switch(Array[(Int32, Control)])
  Select(Array[(Int32, Transfer)])
}

///|
/// Next uses the checked lexical continuation without an extra branch.
/// Break/Continue are lexically scoped. Enter first selects an entry of a
/// multiple-entry component; Dispatch selects its next iteration. Exit targets
/// an exported block in another region.
#derive(Eq)
pub(all) enum Transfer {
  Next
  Break(Int32)
  Enter(Int32)
  Continue(Int32)
  Dispatch(Int32)
  Exit
}

///|
pub struct Region {
  members : Array[Int32]
  entries : Array[Int32]
  control : Control
}

///|
pub struct Plan {
  source : @direct_ir.Program
  regions : Array[Region]
  owner : Array[Int32]
  addresses : Array[Int32]
  stride : Int32
  // When present, outer Run nodes are logical regions in one function.
  // Each inner Exit still targets a specific block through addresses.
  region_control : Control?
}

///|
pub suberror InvalidControl {
  InvalidControl(String)
}

///|
fn require(ok : Bool, message : String) -> Unit raise InvalidControl {
  if !ok {
    raise InvalidControl(message)
  }
}

///|
pub fn Plan::address(self : Plan, label : Int32) -> Int32 {
  let address = self.addresses[label]
  guard! address >= 0
  address
}

///|
pub fn Control::uses_dispatch(self : Control) -> Bool {
  match self {
    Dispatch(_) => true
    Sequence(nodes) => nodes.any(n => n.uses_dispatch())
    Scope(_, body) | Loop(_, body) => body.uses_dispatch()
    Switch(cases) => cases.any(p => p.1.uses_dispatch())
    Run(_) | Select(_) => false
  }
}

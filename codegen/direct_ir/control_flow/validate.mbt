///|
priv enum Destination {
  Block(Int32)
  Choice(Set[Int32])
  Gate
}

///|
fn first(control : Control) -> Destination raise InvalidControl {
  match control {
    Run(label, _) => Block(label)
    Sequence(nodes) => {
      require(!nodes.is_empty(), "empty control sequence")
      first(nodes[0])
    }
    Scope(_, body) | Loop(_, body) => first(body)
    Dispatch(_, entries, _) => Choice(Set(entries))
    Switch(cases) => Choice(Set(cases.map(p => p.0)))
    Select(_) => Gate
  }
}

///|
priv struct ControlCheck {
  members : Set[Int32]
  entries : Set[Int32]
  successors : (Int32) -> Array[Int32]
  exported : Set[Int32]
  blocks : Set[Int32]
  scopes : Set[Int32]
  used_breaks : Set[Int32]
  selectors : Ref[Int32]
  breaks : Map[Int32, Destination]
  loops : Map[Int32, Destination]
  selector : Set[Int32]?
}

///|
fn ControlCheck::route(
  self : ControlCheck,
  target : Int32,
  route : Transfer,
  next : Destination?,
) -> Unit raise InvalidControl {
  if route is Exit {
    require(
      !self.members.contains(target) && self.exported.contains(target),
      "exit must target another region's entry",
    )
  } else {
    require(self.members.contains(target), "local route leaves its region")
  }
  match route {
    Next =>
      require(
        next is Some(Block(label)) && target == label,
        "fallthrough changes its CFG destination",
      )
    Exit => ()
    Break(id) | Enter(id) => {
      guard self.breaks.get(id) is Some(destination) else {
        raise InvalidControl("break outside its lexical scope")
      }
      self.used_breaks.insert(id)
      self.destination(target, route, destination)
    }
    Continue(id) | Dispatch(id) => {
      guard self.loops.get(id) is Some(destination) else {
        raise InvalidControl("continue outside its lexical loop")
      }
      self.destination(target, route, destination)
    }
  }
}

///|
fn ControlCheck::destination(
  _self : ControlCheck,
  target : Int32,
  route : Transfer,
  destination : Destination,
) -> Unit raise InvalidControl {
  match (route, destination) {
    (Break(_) | Continue(_), Block(label)) =>
      require(target == label, "structured edge changes its CFG destination")
    (Enter(_), Choice(entries)) | (Dispatch(_), Choice(entries)) =>
      require(entries.contains(target), "unknown dispatcher entry")
    _ => raise InvalidControl("wrong kind of structured transfer")
  }
}

///|
fn ControlCheck::scope(
  self : ControlCheck,
  id : Int32,
) -> Unit raise InvalidControl {
  require(id >= 0, "invalid scope identifier")
  require(!self.scopes.contains(id), "duplicate scope identifier")
  self.scopes.insert(id)
}

///|
/// Independently resolve lexical continuations and compare every source edge.
/// A Run executes the original instructions and branch tree unchanged, so
/// these edge checks establish a weak bisimulation modulo administrative
/// scopes. Labelled scopes may complete at their checked continuation; loop
/// bodies must not fall through into an accidental implicit iteration.
fn ControlCheck::node(
  self : ControlCheck,
  control : Control,
  next : Destination?,
) -> Bool raise InvalidControl {
  match control {
    Run(label, routes) => {
      require(self.members.contains(label), "Run in the wrong region")
      require(!self.blocks.contains(label), "duplicated source block")
      self.blocks.insert(label)
      let targets = Set((self.successors)(label))
      require(routes.length() == targets.length(), "incomplete route map")
      for target in targets {
        guard routes.get(target) is Some(route) else {
          raise InvalidControl("missing CFG edge")
        }
        self.route(target, route, next)
      }
      routes.iter().any(p => p.1 is Next)
    }
    Select(arms) => {
      self.selectors.val += 1
      require(
        Set(arms.map(p => p.0)) == self.entries &&
        arms.length() == self.entries.length(),
        "entry selector differs from region interface",
      )
      for (target, route) in arms {
        self.route(target, route, next)
      }
      arms.any(p => p.1 is Next)
    }
    Sequence(nodes) => {
      require(!nodes.is_empty(), "empty sequence")
      let mut completes = true
      for index, node in nodes {
        require(completes, "unreachable lexical continuation")
        let continuation = if index + 1 < nodes.length() {
          Some(first(nodes[index + 1]))
        } else {
          next
        }
        completes = self.node(node, continuation)
      }
      completes
    }
    Scope(id, body) => {
      self.scope(id)
      guard next is Some(destination) else {
        raise InvalidControl("forward scope has no continuation")
      }
      let breaks = self.breaks.copy()
      breaks[id] = destination
      ignore({ ..self, breaks, }.node(body, next))
      require(self.used_breaks.contains(id), "unused forward scope")
      true
    }
    Loop(id, body) => {
      self.scope(id)
      let destination = first(body)
      require(destination is Block(_), "loop has no unique header")
      let loops = self.loops.copy()
      loops[id] = destination
      require(!{ ..self, loops, }.node(body, None), "loop body falls through")
      false
    }
    Dispatch(id, entries, body) => {
      self.scope(id)
      let headers = Set(entries)
      require(
        !entries.is_empty() && headers.length() == entries.length(),
        "invalid dispatch",
      )
      require(
        first(body) is Choice(selected) && selected == headers,
        "wrong dispatcher header",
      )
      let loops = self.loops.copy()
      loops[id] = Choice(headers)
      require(
        !{ ..self, loops, selector: Some(headers), }.node(body, None),
        "dispatcher falls through",
      )
      false
    }
    Switch(cases) => {
      require(
        self.selector == Some(Set(cases.map(p => p.0))),
        "selector outside its dispatcher",
      )
      require(
        Set(cases.map(p => p.0)).length() == cases.length(),
        "duplicate dispatcher case",
      )
      let mut completes = false
      for (label, body) in cases {
        require(
          first(body) is Block(entry) && entry == label,
          "dispatch selects wrong block",
        )
        completes = self.node(body, next) || completes
      }
      completes
    }
  }
}

///|
/// Check the lexical destinations against the graph independently at either
/// level. Only an externally callable entry is a valid escape from a region.
fn check_control(
  control : Control,
  members : Set[Int32],
  entries : Array[Int32],
  successors : (Int32) -> Array[Int32],
  exported : Set[Int32],
) -> Unit raise InvalidControl {
  let check = ControlCheck::{
    members,
    entries: Set(entries),
    successors,
    exported,
    blocks: Set([]),
    scopes: Set([]),
    used_breaks: Set([]),
    selectors: Ref(0),
    breaks: Map([]),
    loops: Map([]),
    selector: None,
  }
  require(first(control) is Gate, "region bypasses its entry selector")
  require(!check.node(control, None), "region falls through")
  require(check.selectors.val == 1, "duplicated entry selector")
  require(check.blocks == members, "region loses a source block")
}

///|
pub fn Plan::validate(self : Plan) -> Unit raise InvalidControl {
  let count = self.source.blocks.length()
  require(
    self.owner.length() == count && self.addresses.length() == count,
    "invalid tables",
  )
  require(self.stride > 0, "invalid address stride")
  require((self.stride & (self.stride - 1)) == 0, "non-binary address stride")
  let members = Set([])
  let exported = Set::from_iter(
    self.regions.iter().flat_map(r => r.entries.iter()),
  )
  for index, region in self.regions {
    require(!region.entries.is_empty(), "region has no entry")
    require(region.entries.length() <= self.stride, "entry address overflow")
    for node in region.members {
      require(
        node >= 0 && node < count && !members.contains(node),
        "invalid partition",
      )
      members.insert(node)
      require(self.owner[node] == index, "inconsistent region ownership")
    }
    for offset, entry in region.entries {
      require(region.members.contains(entry), "entry not in its region")
      require(
        self.addresses[entry] == index * self.stride + offset,
        "invalid entry address",
      )
    }
  }
  for label, address in self.addresses {
    require(
      (address >= 0) == exported.contains(label),
      "invalid exported address",
    )
  }
  for region in self.regions {
    check_control(
      region.control,
      Set(region.members),
      region.entries,
      label => self.source.blocks[label].terminator.successors(),
      exported,
    )
  }
  require(members.length() == count, "partition loses a source block")
  for entry in self.source.entries {
    require(exported.contains(entry.block), "parser entry is not exported")
  }
  if self.region_control is Some(control) {
    self.region_graph().check_region_control(control)
  }
}

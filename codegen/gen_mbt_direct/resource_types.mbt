///|
/// Symbols come from the same field declarations as YYContext. Only immediate
/// scalars are promoted: references keep their existing ownership protocol.
priv struct ResourceCatalog {
  fields : Array[@mbt_ast.Field]
  names : Map[String, Int32]
}

///|
fn ResourceCatalog::new(fields : Array[@mbt_ast.Field]) -> ResourceCatalog {
  let fields = fields.filter(field => {
    field.type_ is Constr(pkg=None, "Int" | "Bool", [])
  })
  let names = Map([])
  for id, field in fields {
    names[field.name] = id
  }
  { fields, names, }
}

///|
fn ResourceCatalog::place(
  self : ResourceCatalog,
  expr : @mbt_ast.Expr,
) -> Int32? {
  match expr {
    Field(Ident("_env"), Named(name)) => self.names.get(name)
    _ => None
  }
}

///|
fn ResourceCatalog::stored(self : ResourceCatalog, id : Int32) -> @mbt_ast.Expr {
  Field(Ident("_env"), Named(self.fields[id].name))
}

///|
fn resource_local(id : Int32) -> String {
  "_yy_resource_\{id}"
}

///|
/// Backward transfer: reads union (live-out minus kills). Writes is a may-set
/// used to synchronize helpers, not a claim that every path overwrites a field.
priv struct ResourceEffect {
  reads : Set[Int32]
  kills : Set[Int32]
  writes : Set[Int32]
  exits : Bool
}

///|
// Effect sets are read-only once published. This lets empty effects,
// unchanged unions and single writes share their sets. Only fresh
// accumulators may be updated in place.
let no_resources : Set[Int32] = Set([])

///|
let no_resource_effect : ResourceEffect = {
  reads: no_resources,
  kills: no_resources,
  writes: no_resources,
  exits: false,
}

///|
fn resource_union(a : Set[Int32], b : Set[Int32]) -> Set[Int32] {
  if a.is_empty() {
    b
  } else if b.is_subset(a) {
    a
  } else {
    a.union(b)
  }
}

///|
fn ResourceEffect::write(id : Int32) -> ResourceEffect {
  let written = Set([id])
  { ..no_resource_effect, kills: written, writes: written, }
}

///|
fn ResourceEffect::is_empty(self : ResourceEffect) -> Bool {
  !self.exits &&
  self.reads.is_empty() &&
  self.writes.is_empty() &&
  self.kills.is_empty()
}

///|
// Skipping a branch or taking zero loop iterations preserves all incoming
// values, even if executing it would overwrite some of them.
fn ResourceEffect::optional(self : ResourceEffect) -> ResourceEffect {
  if self.kills.is_empty() {
    self
  } else {
    { ..self, kills: no_resources, }
  }
}

///|
fn ResourceEffect::then(
  self : ResourceEffect,
  next : ResourceEffect,
) -> ResourceEffect {
  if self.is_empty() {
    return next
  }
  if next.is_empty() {
    return self
  }
  {
    reads: self.before(next.reads),
    // A later store cannot kill the incoming value on an earlier exit path.
    kills: if self.exits {
      self.kills
    } else {
      resource_union(self.kills, next.kills)
    },
    writes: resource_union(self.writes, next.writes),
    exits: self.exits || next.exits,
  }
}

///|
fn ResourceEffect::choice(
  self : ResourceEffect,
  other : ResourceEffect,
) -> ResourceEffect {
  if self.is_empty() {
    return other.optional()
  }
  if other.is_empty() {
    return self.optional()
  }
  {
    reads: resource_union(self.reads, other.reads),
    kills: if self.kills.is_empty() || other.kills.is_empty() {
      no_resources
    } else {
      self.kills.intersection(other.kills)
    },
    writes: resource_union(self.writes, other.writes),
    exits: self.exits || other.exits,
  }
}

///|
fn ResourceEffect::before(
  self : ResourceEffect,
  after : Set[Int32],
) -> Set[Int32] {
  if after.is_empty() {
    return self.reads
  }
  let live = if self.kills.is_empty() {
    after
  } else {
    after.difference(self.kills)
  }
  resource_union(self.reads, live)
}

///|
fn ResourceEffect::observed(self : ResourceEffect) -> Set[Int32] {
  self.before(self.writes)
}

///|
// A compound assignment to a field emits one field expression but
// performs two frame accesses (read and write).
priv struct FieldUse {
  mut nodes : Int32
  mut accesses : Int32
}

///|
// Collected once per lowered block, before promotion or partitioning.
// Repeated calls and jumps are distinct sites in the emitted code.
priv struct ResourceUsage {
  fields : Map[Int32, FieldUse]
  calls : Array[ResourceEffect]
  jumps : Array[Int32]
}

///|
fn ResourceUsage::new() -> ResourceUsage {
  { fields: Map([]), calls: [], jumps: [], }
}

///|
fn ResourceUsage::record(self : ResourceUsage, id : Int32) -> Unit {
  let field = self.fields.get_or_init(id, () => { nodes: 0, accesses: 0, })
  field.nodes += 1
  field.accesses += 1
}

///|
priv struct ResourceAnalyzer {
  catalog : ResourceCatalog
  helpers : Map[String, ResourceEffect]
  mut usage : ResourceUsage
  mut supported : Bool
}

///|
priv struct ResourcePlan {
  catalog : ResourceCatalog
  helpers : Map[String, ResourceEffect]
  effects : Array[ResourceEffect]
  usage : Array[ResourceUsage]
  successors : Array[Array[Int32]]
  live : Array[Set[Int32]]
}

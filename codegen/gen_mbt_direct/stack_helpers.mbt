///|
/// Diagnostics observe the stack at the last shift. Keep the first displaced
/// state inline and materialize a suffix only on a second distinct overwrite.
/// Both buffers are bounded by the maximum materialized LR depth. Semantic
/// arrays are independent and are never retained by diagnostic snapshots.
fn state_stack_item(
  saves : Bool,
  diagnostics~ : Bool,
  journal~ : Bool,
) -> @mbt_ast.Item {
  let fields : Array[@mbt_ast.Field] = [
    {
      name: "values",
      type_: @mbt_common.named_type("Array", [type_("Int")]),
      mutable: false,
    },
    { name: "depth", type_: type_("Int"), mutable: true, },
  ]
  if diagnostics {
    fields.push({ name: "checkpoint", type_: type_("Int"), mutable: saves, })
  }
  if journal {
    fields.append([
      { name: "saved_prefix", type_: type_("Int"), mutable: true, },
      { name: "saved_state", type_: type_("Int"), mutable: true, },
      {
        name: "undo",
        type_: @mbt_common.named_type("Array", [type_("Int")]),
        mutable: false,
      },
    ])
  }
  @mbt_ast.item(Struct("YYStateStack", fields), visibility=Private)
}

///|
fn stack_field(name : String) -> @mbt_ast.Expr {
  Field(Ident("stack"), Named(name))
}

///|
fn state_write(
  stack : @mbt_ast.Expr,
  state : @mbt_ast.Expr,
) -> Array[@mbt_ast.Stmt] {
  let depth = @mbt_ast.Expr::Field(stack, Named("depth"))
  [
    array_stack_write(Field(stack, Named("values")), depth, state),
    Augment(depth, Add, Int(1)),
  ]
}

///|
// saved_prefix == checkpoint means empty, regardless of stale storage.
// Otherwise saved_prefix is the first overwritten index and saved_state holds
// its original LR state, or the entire suffix is in undo. LR states are
// nonnegative, so the latter case can use a sentinel without a separate tag.
const DENSE_JOURNAL = -1

///|
fn checkpoint_value(
  index : @mbt_ast.Expr,
  first : @mbt_ast.Expr,
) -> @mbt_ast.Expr {
  If(
    Binary(Equal, index, first),
    value_block(stack_field("saved_state")),
    Some(value_block(Index(stack_field("values"), index))),
  )
}

///|
fn undo_index(index : @mbt_ast.Expr) -> @mbt_ast.Expr {
  Binary(Subtract, Binary(Subtract, stack_field("checkpoint"), index), Int(1))
}

///|
// On promotion copy down to the lower of the two indices, substituting the
// saved state for the first overwrite. When extending an existing suffix,
// the loop starts below first and reads only untouched values.
fn state_extend_undo_item() -> @mbt_ast.Item {
  let prefix = stack_field("saved_prefix")
  let saved = stack_field("saved_state")
  @mbt_ast.item(
    Function(
      @mbt_ast.function(
        "yy_stack_extend_undo",
        [typed("stack", type_("YYStateStack"))],
        body([
          binding("first", prefix),
          binding(
            "limit",
            call("Int::min", [stack_field("depth"), Ident("first")]),
          ),
          Eval(
            If(
              Binary(GreaterEqual, saved, Int(0)),
              body([Assign(prefix, stack_field("checkpoint"))]),
              None,
            ),
          ),
          While(
            Binary(Greater, prefix, Ident("limit")),
            body([
              Augment(prefix, Subtract, Int(1)),
              binding("prior", checkpoint_value(prefix, Ident("first"))),
              array_stack_write(
                stack_field("undo"),
                undo_index(prefix),
                Ident("prior"),
              ),
            ]),
          ),
          Assign(saved, Int(DENSE_JOURNAL)),
        ]),
        result=type_("Unit"),
      ),
    ),
    attributes=[{ name: "inline", arguments: [Positional(Ident("never"))], }],
  )
}

///|
fn preserve_checkpoint_slot() -> @mbt_ast.Stmt {
  let depth = stack_field("depth")
  let prefix = stack_field("saved_prefix")
  let checkpoint = stack_field("checkpoint")
  let saved = stack_field("saved_state")
  let extend_undo : @mbt_ast.Expr = If(
    Binary(Or, Binary(Less, depth, prefix), Binary(GreaterEqual, saved, Int(0))),
    value_block(call("yy_stack_extend_undo", [Ident("stack")])),
    None,
  )
  Eval(
    If(
      Binary(
        And,
        Binary(Less, depth, checkpoint),
        Binary(NotEqual, depth, prefix),
      ),
      value_block(
        If(
          Binary(Equal, prefix, checkpoint),
          body([
            Assign(prefix, depth),
            Assign(saved, Index(stack_field("values"), depth)),
          ]),
          Some(value_block(extend_undo)),
        ),
      ),
      None,
    ),
  )
}

///|
fn state_push_item(journal~ : Bool) -> @mbt_ast.Item {
  @mbt_ast.item(
    Function(
      @mbt_ast.function(
        if journal {
          "yy_stack_push"
        } else {
          "yy_stack_push_unprotected"
        },
        [typed("stack", type_("YYStateStack")), typed("state", type_("Int"))],
        body(
          [
            ..if journal {
              [preserve_checkpoint_slot()]
            } else {
              []
            },
            ..state_write(Ident("stack"), Ident("state")),
          ],
        ),
        result=type_("Unit"),
      ),
    ),
  )
}

///|
fn state_checkpoint_item(journal~ : Bool) -> @mbt_ast.Item {
  @mbt_ast.item(
    Function(
      @mbt_ast.function(
        "yy_stack_checkpoint",
        [typed("stack", type_("YYStateStack"))],
        body(
          [
            Assign(stack_field("checkpoint"), stack_field("depth")),
            ..if journal {
              [
                @mbt_ast.Stmt::Assign(
                  stack_field("saved_prefix"),
                  stack_field("depth"),
                ),
              ]
            } else {
              []
            },
          ],
        ),
        result=type_("Unit"),
      ),
    ),
  )
}

///|
fn state_snapshot_item(journal~ : Bool) -> @mbt_ast.Item {
  let list = @mbt_common.named_type("@list.List", [type_("Int")])
  let i = @mbt_ast.Expr::Ident("i")
  let value = if !journal {
    @mbt_ast.Expr::Index(stack_field("values"), i)
  } else {
    let prefix = stack_field("saved_prefix")
    @mbt_ast.Expr::If(
      Binary(
        And,
        Binary(GreaterEqual, i, prefix),
        Binary(Equal, stack_field("saved_state"), Int(DENSE_JOURNAL)),
      ),
      value_block(Index(stack_field("undo"), undo_index(i))),
      Some(value_block(checkpoint_value(i, prefix))),
    )
  }
  @mbt_ast.item(
    Function(
      @mbt_ast.function(
        "yy_stack_snapshot",
        [typed("stack", type_("YYStateStack"))],
        body(
          [
            LetMut("states", Some(list), call("@list.List", [Array([])])),
            For(
              [("i", Int(0))],
              Some(Binary(Less, i, stack_field("checkpoint"))),
              [("i", Binary(Add, i, Int(1)))],
              body([
                Assign(
                  Ident("states"),
                  call("@list.cons", [value, Ident("states")]),
                ),
              ]),
            ),
          ],
          result=Ident("states"),
        ),
        result=list,
      ),
    ),
  )
}

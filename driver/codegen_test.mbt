///|
test "CRLF grammar comments render like LF comments" {
  let source = "%token A EOF\n%start start\n%%\nstart:\n  A EOF\n  { () }\n"
  fn generate(source : String) -> String {
    @driver.compile(
      source,
      filename="parser.mly",
      mode=JsonCst,
      input_mode=Pull,
      token_payload_rewrite=NoPayload,
      force_int_position=true,
      generator=@gen_mbt_table.compress_generator,
    )
  }
  assert_true(
    generate(source.replace_all(old="\n", new="\r\n")) == generate(source),
  )
}

///|
test "JSON CST generation shares nonterminal construction" {
  let grammar =
    #|%position<Int>
    #|%token<Int> NUMBER
    #|%token MARK EOF
    #|%start start
    #|%%
    #|start: prefix atom EOF { () };
    #|prefix: { () } | MARK { () };
    #|%inline atom: NUMBER { () };
  for
    generator in [
      @gen_mbt.generator, @gen_mbt_direct.generator, @gen_mbt_table.generator, @gen_mbt_table.compress_generator,
    ] {
    for input_mode in [@driver.InputMode::Array, Pull] {
      let output = @driver.compile(
        grammar,
        filename="shared_cst.mbty",
        mode=JsonCst,
        input_mode~,
        generator~,
      )
      assert_eq(output.split("\"NONTERMINAL\"").count() - 1, 1)
    }
    let output = @driver.compile(
      grammar,
      filename="shared_cst.mbty",
      generator~,
    )
    assert_eq(output.split("\"NONTERMINAL\"").count() - 1, 0)
  }
}

///|
test "direct Unit positions have no register storage" {
  let grammar =
    #|%token<Int> NUMBER
    #|%start<(Unit, Unit)> start empty
    #|%%
    #|start: NUMBER { $loc };
    #|empty: { $loc };
  for input_mode in [@driver.InputMode::Array, Pull] {
    for mode in [@driver.Mode::Default, JsonCst] {
      let output = @driver.compile(
        grammar,
        filename="unit_positions.mbty",
        input_mode~,
        mode~,
        generator=@gen_mbt_direct.generator,
      )
      assert_false(output.contains("_yy_position_"))
      assert_false(output.contains("initial_position"))
    }
  }
}

///|
test "default O1 and reserved O0 preserve the same output" {
  let grammar =
    #|%position<Int>
    #|%token<Int> NUMBER
    #|%start<Int> start
    #|%%
    #|start: NUMBER { $1 };
  for input_mode in [@driver.InputMode::Array, Pull] {
    let expected = @driver.compile(
      grammar,
      filename="optimization.mbty",
      input_mode~,
      generator=@gen_mbt_direct.generator,
    )
    for optimization_level in [@codegen.OptimizationLevel::O0, O1] {
      let output = @driver.compile(
        grammar,
        filename="optimization.mbty",
        input_mode~,
        generator=@gen_mbt_direct.new(optimization_level~),
      )
      assert_eq(output, expected)
    }
  }
}

///|
test "split direct O2 regions call known destinations with a bounded chain" {
  let names = Array::makei(70, i => "entry\{i}")
  let rules = names.mapi((i, name) => "\{name}: A EOF { \{i} };")
  let grammar = "%token A EOF\n%start<Int> " +
    names.join(" ") +
    "\n%%\n" +
    rules.join("\n")
  fn generate(level : @codegen.OptimizationLevel) {
    @driver.compile(
      grammar,
      filename="regions.mbty",
      generator=@gen_mbt_direct.new(optimization_level=level),
      no_comments=true,
    )
  }
  let o2 = generate(O2)
  let regions = o2.split("fn _yy_region_").count() - 1
  assert_true(regions > 1)
  assert_eq(o2.split("if _remaining == 0").count() - 1, regions)
  assert_true(o2.contains("return _yy_region_"))
  assert_true(o2.contains("_env, _remaining - 1"))
  assert_true(o2.contains("return yy_stop(_env)"))
  let o1 = generate(O1)
  assert_true(o1.contains("fn _yy_region_"))
  assert_false(o1.contains("_remaining"))
  assert_false(o1.contains("return _yy_region_"))
}

///|
test "direct O2 reuses array spans and still clears token payloads" {
  let grammar =
    #|%position<(Int, Int)>
    #|%token VALUE EOF
    #|%start<Unit> start
    #|%%
    #|start: VALUE EOF { () };
  fn generate(input_mode : @driver.InputMode) {
    @driver.compile(
      grammar,
      filename="positions.mbty",
      input_mode~,
      mode=JsonCst,
      generator=@gen_mbt_direct.new(optimization_level=O2),
    )
  }
  let array = generate(Array)
  assert_false(array.contains("last_pos"))
  assert_true(array.contains("_yy_token_start : (Int, Int) = initial_position"))
  assert_true(array.contains("_yy_token_end : (Int, Int) = initial_position"))
  assert_true(array.contains("_yy_token_start = _yy_token_end"))
  assert_false(array.contains("_yy_token_end.unwrap()"))
  let pull = generate(Pull)
  assert_true(pull.contains("_yy_token_start = None"))
  assert_true(pull.contains("_yy_token_end = None"))
  for output in [array, pull] {
    assert_true(output.contains("_yy_token_token = None"))
    assert_true(output.contains("_yy_token_value = Json::null()"))
  }
}

///|
test "direct O2 combines reductions and uses fixed state buffers in both layouts" {
  // Several enclosing contexts share the same precedence ladder. The
  // innermost operator determines how far a chain is allowed to reduce.
  let levels = Array::makei(4, i => {
    let next = i + 1
    "e\{i} -> Int: e\{next} { $1 + $startpos($1) }" +
    " | e\{i} OP\{i} e\{next} { $1 + $3 + $endpos($3) };"
  })
  fn generate(n : Int32, level : @codegen.OptimizationLevel) {
    let tokens = Array::makei(n, i => "L\{i} R\{i}")
    let groups = Array::makei(n, i => " | L\{i} e0 R\{i} { $2 + $endpos($3) }")
    let grammar = [
      "%position<Int>",
      "%token<Int> N",
      "%token OP0 OP1 OP2 OP3 POST EOF " + tokens.join(" "),
      "%start<Int> start",
      "%%",
      "start: e0 EOF { $1 };",
      ..levels,
      "e4 -> Int: N { $1 } | e4 POST { $1 }" + groups.join("") + ";",
    ].join("\n")
    @driver.compile(
      grammar,
      filename="chains.mbty",
      generator=@gen_mbt_direct.new(optimization_level=level),
      no_comments=true,
    )
  }
  let single = generate(2, O2)
  assert_false(single.contains("fn _yy_region_"))
  assert_true(single.contains("let _yy_chain_state"))
  assert_true(single.contains("let _yy_chain_token"))
  assert_true(single.contains("fn yy_stack_grow(stack : YYStateStack)"))
  let split = generate(23, O2)
  assert_true(split.contains("fn _yy_region_"))
  assert_true(split.contains("let _yy_chain_state"))
  assert_true(split.contains("fn yy_stack_grow(stack : YYContext)"))
  assert_true(split.contains("yy_stack_checkpoint(_env)"))
  assert_true(split.contains("yy_stack_snapshot(_env)"))
  assert_false(split.contains("YYStateStack"))
  assert_true(split.contains("_env._yy_token_start = _env._yy_token_end"))
  for output in [single, split] {
    assert_false(output.contains("last_pos"))
    assert_true(output.contains("mut values : FixedArray[Int]"))
    assert_true(output.contains("values.blit_to("))
  }
  let ordinary = generate(2, O1)
  assert_true(ordinary.contains("last_pos"))
  assert_false(ordinary.contains("_yy_chain_"))
  assert_false(ordinary.contains("yy_stack_grow"))
  assert_true(ordinary.contains("values : Array[Int]"))
}

///|
test "direct O2 omits state storage when no LR stack is needed" {
  let grammar =
    #|%token A
    #|%start<Int> start
    #|%%
    #|start: A { 0 };
  let output = @driver.compile(
    grammar,
    filename="stackless.mbty",
    generator=@gen_mbt_direct.new(optimization_level=O2),
  )
  assert_false(output.contains("YYStateStack"))
  assert_false(output.contains("yy_stack_grow"))
  assert_false(output.contains("FixedArray::make"))
}

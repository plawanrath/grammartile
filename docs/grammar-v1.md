# GrammarTile V1 baked grammar — JSON

V1 ships with a single grammar baked into the NFA transition matrix and the
stack-action LUTs at synthesis time. The grammar is **standard JSON**:
objects, arrays, strings, numbers, and the literals `true`/`false`/`null`.

The chip recognises literals **case-strict** — `True`, `TRUE`, `truE` are all
rejected. Uppercase `E` in a number exponent is fine (`1.5E10`); uppercase
final `E` in a literal is not (`truE` rejected).

## Recognised language

```ebnf
value     = object | array | string | number | "true" | "false" | "null"
object    = "{" [ pair ("," pair)* ] "}"
pair      = string ":" value
array     = "[" [ value ("," value)* ] "]"
string    = '"' char* '"'
char      = unescaped | "\" any-byte             ;; V1 accepts any byte after \
unescaped = any byte except '"' and '\'
number    = "-"? ("0" | [1-9] [0-9]*) ("." [0-9]+)? ([eE] [+\-]? [0-9]+)?
```

V1 omits these JSON Schema features (deferred to V2 + a writable transition RAM):

- **`\uXXXX` precise hex validation**. V1 accepts any byte after `\`; the
  host can post-validate the 4 hex digits if the grammar requires it.
- **`$ref` recursion**. Needs unbounded grammar stack; chip stack is 16-deep
  symbol-only, not full grammar context.
- Property-name set constraints (`required`, `additionalProperties: false`).
- `enum` over arbitrary literals beyond `true`/`false`/`null`.

## Character classes (256 → 5-bit, 29 classes)

| Class | Name        | Members |
|-------|-------------|---------|
| 0     | `WS`        | space `0x20`, tab `0x09`, CR `0x0D`, LF `0x0A` |
| 1     | `LBRACE`    | `{` |
| 2     | `RBRACE`    | `}` |
| 3     | `LBRACK`    | `[` |
| 4     | `RBRACK`    | `]` |
| 5     | `COMMA`     | `,` |
| 6     | `COLON`     | `:` |
| 7     | `QUOTE`     | `"` |
| 8     | `BSLASH`    | `\` |
| 9     | `MINUS`     | `-` |
| 10    | `PLUS`      | `+` |
| 11    | `DIGIT0`    | `0` |
| 12    | `DIG19`     | `1`..`9` |
| 13    | `DOT`       | `.` |
| 14    | `EE_LO`     | `e` (lowercase) |
| 15    | `T`         | `t` |
| 16    | `R`         | `r` |
| 17    | `U`         | `u` |
| 18    | `F`         | `f` (lowercase) |
| 19    | `A`         | `a` |
| 20    | `L`         | `l` |
| 21    | `S`         | `s` |
| 22    | `N`         | `n` |
| 23    | `B`         | `b` (lowercase) |
| 24    | `SLASH`     | `/` |
| 25    | `HEX_LO_CD` | `c`, `d` (lowercase hex letters not already classified) |
| 26    | `HEX_UP_AF` | `A`, `B`, `C`, `D`, `F` (uppercase hex letters minus E) |
| 27    | `EE_UP`     | `E` (uppercase only) |
| 28    | `STR_BODY`  | every other byte (any other letter, control, high-bit byte) |

The case-strict literal recognition relies on `EE_LO` being a separate class
from `EE_UP`, and on each literal letter being a unique class. Number
exponents accept `EE_LO | EE_UP` interchangeably.

## NFA states (one-hot in `state[63:0]`)

| Bit | Name              | Meaning |
|-----|-------------------|---------|
| 0   | `S0_BETWEEN`      | start / between top-level values |
| 1   | `S1_OBJ_EXPK`     | in object, expect key             |
| 2   | `S2_OBJ_AFTK`     | in object, key string just closed (expect `:`) |
| 3   | `S3_OBJ_EXPV`     | in object, after `:`, expect value |
| 4   | `S4_ARR_EXPV`     | in array, expect value             |
| 5   | `S5_STR`          | string content (this string is a value) |
| 6   | `S6_KSTR`         | string content (this string is an object key) |
| 7   | `S7_STR_ESC`      | string after backslash (value)     |
| 8   | `S8_KSTR_ESC`     | string after backslash (key)       |
| 9   | `S9_NUM_NEEDD`    | number after `-`, expect digit     |
| 10  | `S10_NUM_INTZ`    | number int = `0` (no more int digits) |
| 11  | `S11_NUM_INTNZ`   | number int 1–9.. (more digits ok)  |
| 12  | `S12_NUM_AFTDOT`  | number after `.`, expect digit     |
| 13  | `S13_NUM_FRAC`    | number fractional digits           |
| 14  | `S14_NUM_EXPI`    | number after `e`/`E`, expect sign or digit |
| 15  | `S15_NUM_EXPS`    | number after exponent sign, expect digit |
| 16  | `S16_NUM_EXPD`    | number exponent digits             |
| 17  | `S17_LIT_T1`      | saw `t`, expect `r` |
| 18  | `S18_LIT_T2`      | saw `tr`, expect `u` |
| 19  | `S19_LIT_T3`      | saw `tru`, expect `e` (lowercase only) |
| 20  | `S20_LIT_F1`      | saw `f`, expect `a` |
| 21  | `S21_LIT_F2`      | saw `fa`, expect `l` |
| 22  | `S22_LIT_F3`      | saw `fal`, expect `s` |
| 23  | `S23_LIT_F4`      | saw `fals`, expect `e` (lowercase only) |
| 24  | `S24_LIT_N1`      | saw `n`, expect `u` |
| 25  | `S25_LIT_N2`      | saw `nu`, expect `l` |
| 26  | `S26_LIT_N3`      | saw `nul`, expect `l` |
| 27–62 | spare           | reserved for V2 (precise `\uXXXX`, etc.) |
| 63  | `S63_ACCEPT`      | a value just completed             |

`S63_ACCEPT` is the universal "value just completed" marker. Its outgoing
transitions read `stack_top` so the chip doesn't need separate per-context
post-value states. The combinational accept signal is
`state[S63_ACCEPT] & stack_empty`.

## Stack symbols

The stack stores 4-bit context tokens describing the enclosing structural
context:

| Symbol | Meaning |
|--------|---------|
| `0x0`  | (unused — sp=0 means empty) |
| `0x1`  | inside `{` (object)         |
| `0x2`  | inside `[` (array)          |
| `0x3`–`0xF` | reserved for V2        |

### Edge actions

- `{`: NFA `S0/S3/S4 → S1_OBJ_EXPK`, **push 0x1**.
- `}`: NFA `S1_OBJ_EXPK | S63_ACCEPT → S63_ACCEPT`, **pop**, requires `top == 0x1`.
- `[`: NFA `S0/S3/S4 → S4_ARR_EXPV`, **push 0x2**.
- `]`: NFA `S4_ARR_EXPV | S63_ACCEPT → S63_ACCEPT`, **pop**, requires `top == 0x2`.

After `S63_ACCEPT`, the next non-WS byte either pops back into the enclosing
context (`,` / `}` / `]`) or signals end-of-stream (when stack is empty → the
host queries accept).

## Possible V2 changes

- Replace the hard-coded NFA transition function with a transition RAM
  programmable over SPI. Roughly +2–4 tiles.
- Widen the stack to 32 deep × 8 wide for deeper grammars.
- Add a writable character-class LUT to support Unicode beyond ASCII.
- Precise `\uXXXX` validation using the spare bits 27–62 of the state vector.

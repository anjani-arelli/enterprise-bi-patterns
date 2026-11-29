# Measure branching: one definition of revenue, everywhere

The single most useful habit I picked up building Power BI models at
enterprise scale: never write the same calculation twice. Every KPI in
the model branches off a small set of base measures, and the base
measures are the only place the business logic lives.

## The problem it solves

A dashboard has fifteen visuals and revenue is defined fifteen slightly
different ways — one measure filters out cancelled orders, another
doesn't; one uses gross, one uses net of discount. Nobody did it on
purpose. Each measure was written fresh for its visual, and the
definitions drifted. Then finance asks why two pages disagree by 2% and
the afternoon is gone.

## The shape

Build a tree. Base measures at the bottom, everything else branching
off them:

```dax
-- Base measures: the only place raw logic lives
[Revenue] =
SUMX (
    Sales,
    Sales[Quantity] * Sales[Unit Price] * ( 1 - Sales[Discount] )
)

[Orders] = DISTINCTCOUNT ( Sales[Order ID] )

[Units] = SUM ( Sales[Quantity] )
```

```dax
-- Branch measures: filter context only, no re-implemented logic
[Revenue LY] =
CALCULATE ( [Revenue], SAMEPERIODLASTYEAR ( 'Date'[Date] ) )

[Revenue YTD] =
CALCULATE ( [Revenue], DATESYTD ( 'Date'[Date] ) )

[Revenue per Order] = DIVIDE ( [Revenue], [Orders] )

[Revenue Growth %] =
DIVIDE ( [Revenue] - [Revenue LY], [Revenue LY] )
```

If the definition of revenue changes — say, cancelled orders now need
excluding — I change `[Revenue]` once and every KPI downstream follows.
That is the whole point.

## Why totals "don't add up" (and branching doesn't fix it)

Newcomers to branching sometimes expect it to fix the classic "the
total row is wrong" problem. It doesn't — that's a different trap.
`SUM` over a column adds the column; a measure like `[Revenue per
Order]` evaluated at the total level divides *total* revenue by *total*
orders, which is correct at that grain but is not the sum of the rows
above it. Both numbers can be right at the same time. If a total must
be the sum of its rows, iterate explicitly:

```dax
-- Sum of per-category revenue-per-order, not the ratio of totals
[Revenue per Order (Summed)] =
SUMX ( VALUES ( Product[Category] ), [Revenue per Order] )
```

Know which one the business actually wants before you pick. Most of
the time they want the ratio of totals — they just don't expect it to
look like the sum of the rows.

## Rules I follow

1. **Base measures are dumb.** A base measure aggregates a fact and
   nothing else — no time intelligence, no filters, no `IF`. If it
   needs a condition, that condition probably belongs in the model
   (a flag column, a proper relationship) rather than in DAX.
2. **One business concept, one base measure.** Revenue is `[Revenue]`,
   full stop. If two teams genuinely mean different things by
   "revenue", name them differently (`[Gross Revenue]`,
   `[Net Revenue]`) — never let two measures with the same name or
   the same loose description quietly disagree.
3. **Branch, don't copy.** The moment you paste a measure's body into
   another measure to tweak one filter, you've created a second
   definition. Use `CALCULATE ( [Base], ... )` instead.
4. **Keep the tree shallow and visible.** I keep a measure table (an
   empty table used only to hold measures) and group related branches
   with display folders, so anyone opening the model can see the tree
   instead of hunting through 200 measures in one flat list.

## When not to branch

One-off calculations that serve a single visual and will never be
reused — a variance callout, a what-if parameter — don't need a base
measure. Branching pays off when a definition is reused; forcing it
everywhere just adds indirection. The test I use: if I'd have to
explain the same logic twice, it belongs in a base measure.

---

Branching is not clever DAX. It's bookkeeping — the boring discipline
of writing each definition exactly once. But it's the difference
between a model where a definition change takes five minutes and one
where it takes a day of hunting through visuals.

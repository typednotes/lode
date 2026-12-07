structure SortableObject where
  key : Int
  payload : String
  deriving DecidableEq

private def largerIndex (items : Array SortableObject) (size candidate best : Nat) : Nat :=
  if candidate < size then
    match items[candidate]?, items[best]? with
    | some item, some current => if item.key > current.key then candidate else best
    | _, _ => best
  else best

private def siftDown : Nat → Array SortableObject → Nat → Nat → Array SortableObject
  | 0, items, _, _ => items
  | fuel + 1, items, size, root =>
    let left := 2 * root + 1
    let best := largerIndex items size left root
    let best := largerIndex items size (left + 1) best
    if best == root then items
    else siftDown fuel (items.swapIfInBounds root best) size best

def heapSortByKey (input : List SortableObject) : List SortableObject := Id.run do
  let mut items := input.toArray
  let size := items.size
  for offset in [:size / 2] do
    items := siftDown size items size (size / 2 - 1 - offset)
  for offset in [:size] do
    let last := size - 1 - offset
    items := siftDown size (items.swapIfInBounds 0 last) last 0
  return items.toList

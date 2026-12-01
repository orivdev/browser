"""Run order: a Williams Latin square, so each browser runs in every position and
follows every other browser equally often (balancing order and carry-over)."""


def williams(items):
    n = len(items)
    if n < 2:
        return [list(items)]
    first = [0]
    lo, hi = 1, n - 1
    for i in range(1, n):
        if i % 2:
            first.append(lo); lo += 1
        else:
            first.append(hi); hi -= 1
    rows = [[items[(x + r) % n] for x in first] for r in range(n)]
    if n % 2:
        rows += [list(reversed(row)) for row in rows]
    return rows


def rounds(items, count):
    """`count` orders, cycling the square. Use a multiple of the square size for full balance."""
    square = williams(items)
    return [square[r % len(square)] for r in range(count)]


def balanced_rounds(items, requested):
    """Whole Williams squares only, so every position and every carry-over pair is equally
    represented: the largest multiple of the square size not above `requested` (at least one
    square). Returns (orders, note)."""
    size = len(williams(items))
    count = max(size, (requested // size) * size)
    note = f"{count // size} Williams square(s) of {size} rounds"
    if count != requested:
        note += f"; {requested} requested"
    return rounds(items, count), note

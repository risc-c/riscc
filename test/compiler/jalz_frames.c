// Keep all three arguments live across an external call (R4-R6 plus link).
extern unsigned next(unsigned);

unsigned inner(unsigned a, unsigned b, unsigned c)
{
    return next(a) + a + b + c;
}

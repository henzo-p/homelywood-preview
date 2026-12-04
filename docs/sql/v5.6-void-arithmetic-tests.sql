-- Homelywood V5.6: read-only arithmetic regression tests.
-- Synthetic fixtures only. No schema changes and no real payment or order.
-- Run on staging. These tests do NOT validate a live mutation RPC, concurrency,
-- permissions, department notifications, payment guards or browser behaviour.
with cases(label,original_qty,unit_cents,void_qty,void_unit_cents,people,expected_qty,expected_cents,expected_shares,expected_valid) as (
 values
 ('partial 1 of 3',3,1750,1,1750,2,2,3500,array[1750,1750],true),
 ('full 3 of 3',3,1750,3,1750,2,0,0,array[0,0],true),
 ('odd-cent split',3,501,2,501,2,1,501,array[251,250],true),
 ('three-person split',4,1001,2,1001,3,2,2002,array[668,667,667],true),
 ('zero-price item',2,0,1,0,1,1,0,array[0],true),
 ('overvoid',2,500,3,500,1,null,null,null,false),
 ('price mismatch',3,1750,1,1500,1,null,null,null,false),
 ('zero quantity',3,1750,0,1750,1,null,null,null,false),
 ('negative quantity',3,1750,-1,1750,1,null,null,null,false)
), computed as (
 select *, void_qty>0 and void_qty<=original_qty and void_unit_cents=unit_cents as valid,
 original_qty-void_qty as remaining_qty,
 original_qty*unit_cents-void_qty*void_unit_cents as remaining_cents
 from cases
), checks as (
 select *, array(select remaining_cents/people+case when n<=mod(remaining_cents,people) then 1 else 0 end from generate_series(1,people) n order by n) as shares
 from computed
)
select label, valid=expected_valid and (not expected_valid or (remaining_qty=expected_qty and remaining_cents=expected_cents and shares=expected_shares)) as passed
from checks order by label;

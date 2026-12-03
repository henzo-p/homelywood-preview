-- Restore the approved public catalog visibility policy split.
-- Anonymous users must never need EXECUTE on manager-only functions.
DROP POLICY "Read categories by visibility" ON public.categories;
DROP POLICY "Read products by visibility" ON public.products;
CREATE POLICY "Public can read active categories" ON public.categories FOR SELECT TO anon,authenticated USING (active = true);
CREATE POLICY "Managers can read all categories" ON public.categories FOR SELECT TO authenticated USING ((SELECT public.is_homelywood_manager()));
CREATE POLICY "Public can read published products" ON public.products FOR SELECT TO anon,authenticated USING (available = true AND EXISTS (SELECT 1 FROM public.categories c WHERE c.id=products.category_id AND c.active=true));
CREATE POLICY "Managers can read all products" ON public.products FOR SELECT TO authenticated USING ((SELECT public.is_homelywood_manager()));

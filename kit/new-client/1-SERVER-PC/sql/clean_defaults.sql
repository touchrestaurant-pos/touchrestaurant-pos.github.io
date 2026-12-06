-- RestoPOS: start a NEW client with an empty menu and blank company details.
-- Removes the demo restaurant that the schema setup creates. Keeps the admin login.
-- Refuses to run if the database already has any sales, so it can never wipe a live store.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.orders) THEN
    RAISE EXCEPTION 'This database already has sales - clean-up refused, nothing was changed.';
  END IF;
END $$;

TRUNCATE public.grv_lines, public.grvs, public.recipe_lines, public.modifiers,
         public.products, public.categories, public.stock_items, public.stock_categories,
         public.suppliers, public.audit_log CASCADE;

UPDATE public.company_settings
   SET company_name = '', trading_name = '', phone = NULL, email = NULL, address = NULL,
       vat_number = NULL, reg_number = NULL, logo_url = NULL, receipt_footer = NULL,
       vat_rate = 15, currency = 'ZAR', updated_at = now();

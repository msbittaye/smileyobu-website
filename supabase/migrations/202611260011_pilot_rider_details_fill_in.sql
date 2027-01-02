-- SmileYobu pilot · Fill in the test rider's details. Change the text between the quotes,
-- then run it in the Supabase SQL Editor. Safe to run again (it just overwrites).
--
-- Photo (optional):
--   1. Supabase → Storage → rider-photos → Upload file → choose the picture.
--   2. Click the uploaded file → "Get URL" (or "Copy URL") → paste it below as photo_url.
--   Leave photo_url as null to show the first letter of the name instead.

update public.riders r
   set display_name   = 'Lamin',               -- name shown to customers
       vehicle_plate  = 'BJL 1234 M',          -- number plate
       vehicle_colour = 'Red',                 -- colour of the motorbike
       vehicle_model  = 'Honda CG 125',        -- model of the motorbike
       photo_url      = null                   -- e.g. 'https://....supabase.co/storage/v1/object/public/rider-photos/lamin.jpg'
  from auth.users u
 where u.id = r.user_id
   and lower(u.email) = 'msbittaye@live.com';  -- the rider account

-- Check
select u.email, r.display_name, r.vehicle_plate, r.vehicle_colour, r.vehicle_model, r.photo_url
  from public.riders r join auth.users u on u.id = r.user_id;

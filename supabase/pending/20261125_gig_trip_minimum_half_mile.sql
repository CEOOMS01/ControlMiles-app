-- PENDING - NOT APPLIED (written 2026-11-25). Apply it only when the app build that
-- contains TripMinimum (lib/logic/trip_minimum.dart) is live on Google Play.
--
-- Why wait: this function decides which closed trips the database deletes. An app that
-- still has the old one-mile rule would tell the driver "not saved", skip the seal and
-- drop the route of a trip that the database kept.
--
-- Rule (owner, 2026-11-25): a personal trip tied to a gig app from start to end (every
-- section has a gig_app other than 'custom', which is General) is kept from 0.5 mi.
-- Everything else keeps the one-mile minimum: General trips, any trip with a General
-- part, and every organization (Fleet) trip.
--
-- Replaces the version from migration 20261107145136
-- (gig_history_lock_one_open_trip_one_mile_minimum). To undo, put back "v_min := 1" with
-- no gig exception.

create or replace function public.fn_discard_zero_mile_trip()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_sections_miles numeric;
  v_all_gig boolean;
  v_min numeric := 1;
begin
  select coalesce(sum(ss.total_miles), 0),
         coalesce(bool_and(coalesce(ss.gig_app, 'custom') <> 'custom'), false)
    into v_sections_miles, v_all_gig
    from public.session_sections ss
   where ss.session_id = new.id;

  if v_all_gig and new.organization_id is null then
    v_min := 0.5;
  end if;

  if coalesce(new.total_miles, 0) < v_min and v_sections_miles < v_min then
    delete from public.sessions where id = new.id;
  else
    perform public.fn_fold_empty_trip_sections(new.id);
  end if;
  return null;
end;
$function$;

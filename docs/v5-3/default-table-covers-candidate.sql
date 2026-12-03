-- V5.3: default cover selection must be recorded atomically with a physical table opening.
-- Existing sessions and payments are intentionally unchanged. Explicit cover edits remain supported.
-- New people default to chargeable; previous explicit exclusions are preserved.
CREATE FUNCTION private.hw53_default_table_covers() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $fn$
DECLARE old_people integer[]; new_people integer[]; actor uuid; start_person integer;
BEGIN
 IF NEW.session_kind <> 'table' OR NEW.closed_at IS NOT NULL THEN RETURN NEW; END IF;
 IF TG_OP='UPDATE' THEN
   IF NEW.covers<=OLD.covers THEN RETURN NEW; END IF;
   SELECT people INTO old_people FROM public.sala_cover_selection WHERE session_id=NEW.id FOR UPDATE;
   start_person:=CASE WHEN FOUND THEN OLD.covers+1 ELSE 1 END;
 ELSE
   start_person:=1;
 END IF;
 actor:=auth.uid();
 IF actor IS NULL THEN RAISE EXCEPTION 'Authenticated cover actor required' USING ERRCODE='42501'; END IF;
 old_people:=coalesce(old_people,'{}'::integer[]);
 SELECT ARRAY(SELECT DISTINCT x FROM unnest(old_people || ARRAY(SELECT generate_series(start_person,NEW.covers))) x ORDER BY x) INTO new_people;
 INSERT INTO public.sala_cover_selection(session_id,people,updated_by)
 VALUES(NEW.id,new_people,actor)
 ON CONFLICT(session_id) DO UPDATE SET people=excluded.people,revision=public.sala_cover_selection.revision+1,updated_by=excluded.updated_by,updated_at=now();
 INSERT INTO public.sala_cover_audit(session_id,actor_id,before_people,after_people)
 VALUES(NEW.id,actor,old_people,new_people);
 RETURN NEW;
END $fn$;
REVOKE ALL ON FUNCTION private.hw53_default_table_covers() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER hw53_default_table_covers AFTER INSERT OR UPDATE OF covers ON public.sala_table_sessions
FOR EACH ROW EXECUTE FUNCTION private.hw53_default_table_covers();

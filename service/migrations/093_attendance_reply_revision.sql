-- Current and immediately preceding answer for an unexpired attendance question.
-- Existing questions remain usable by clients whose grocery reviews have no reply basis.
ALTER TABLE ritc.adult_check ADD COLUMN correctable boolean NOT NULL DEFAULT false CHECK (NOT correctable OR kind='attendance'),
  ADD COLUMN reply_revision integer NOT NULL DEFAULT 0 CHECK (reply_revision >= 0),
  ADD COLUMN previous_answer text CHECK (previous_answer IS NULL OR (kind='attendance' AND previous_answer IN ('home','latePlate','out')));

CREATE FUNCTION ritc.erase_withdrawn_attendance_reply() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog AS $$
BEGIN
  NEW.reply_revision := 0;
  NEW.previous_answer := NULL;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION ritc.erase_withdrawn_attendance_reply() FROM PUBLIC;
CREATE TRIGGER erase_withdrawn_attendance_reply BEFORE UPDATE ON ritc.adult_check
  FOR EACH ROW WHEN (NEW.withdrawn AND NEW.kind='attendance')
  EXECUTE FUNCTION ritc.erase_withdrawn_attendance_reply();

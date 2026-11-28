-- Attribute the immutable original wording, even when two shops choose the same client proposal ID.
ALTER TABLE ritc.shared_meal_change ADD COLUMN moderation_id uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE;
ALTER TABLE ritc.accepted_fallback_revision ADD COLUMN moderation_id uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE;
ALTER TABLE ritc.moderation_case DROP CONSTRAINT moderation_case_source_kind_check,
  ADD CHECK(source_kind IN ('request','clarification','instruction','suggestion','cookCopy','productReference','substitution','pickingRow','cookStep','mealIdea','mealChange','fallbackRecipe'));

-- Client idea IDs are shop-local. A report or removal identifies one published idea across the household.
ALTER TABLE ritc.shared_meal_idea ADD COLUMN moderation_id uuid NOT NULL DEFAULT gen_random_uuid() UNIQUE;
ALTER TABLE ritc.moderation_case DROP CONSTRAINT moderation_case_source_kind_check,
  ADD CHECK(source_kind IN ('request','clarification','instruction','suggestion','cookCopy','productReference','substitution','pickingRow','cookStep','mealIdea'));

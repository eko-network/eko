-- Every block check (posts/following RLS, get_user_by_id, the paginated user
-- lists, search_users) looks for a blocked row in both directions, but those
-- subqueries run under the caller's RLS on blocked. With rows only visible to
-- the blocker, the blocked user never saw the row, so blocking only hid the
-- target from the blocker. Let both parties see the row so the checks apply
-- both ways.
DROP POLICY IF EXISTS "see who you have blocked" ON "public"."blocked";

CREATE POLICY "see blocks involving you" ON "public"."blocked"
FOR SELECT TO "authenticated"
USING (
  (SELECT "auth"."uid"()) = "source_uid"
  OR (SELECT "auth"."uid"()) = "target_uid"
);

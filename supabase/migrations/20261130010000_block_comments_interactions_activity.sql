-- Make blocking apply to comments, interactions and notifications, in both
-- directions. Relies on 20261130000000 letting both parties see blocked rows.

-- ---------------------------------------------------------------------------
-- 1. Reading comments: hide comments whose author is blocked either way.
--    full_comment_info is security_invoker, so paginated_comments,
--    get_comment_by_id, full_post_info.comment_count and comment_likes (whose
--    policy requires a readable comment) all follow from this.
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "allow ead comments if they can read post" ON "public"."comments";
DROP POLICY IF EXISTS "read comments if post readable and not blocked" ON "public"."comments";

CREATE POLICY "read comments if post readable and not blocked" ON "public"."comments"
FOR SELECT TO "authenticated"
USING (
  EXISTS (
    SELECT 1 FROM "public"."posts" "p"
    WHERE "p"."id" = "comments"."parent_post_id"
  )
  AND NOT EXISTS (
    SELECT 1 FROM "public"."blocked" "b"
    WHERE
      ("b"."source_uid" = (SELECT "auth"."uid"()) AND "b"."target_uid" = "comments"."author_uid")
      OR ("b"."source_uid" = "comments"."author_uid" AND "b"."target_uid" = (SELECT "auth"."uid"()))
  )
);

-- ---------------------------------------------------------------------------
-- 2. Interactions: only allow writes against content the caller can read.
--    The posts/comments SELECT policies already exclude blocked authors.
-- ---------------------------------------------------------------------------

-- Comments
DROP POLICY IF EXISTS "Enable insert for users based on user_id" ON "public"."comments";

CREATE POLICY "Enable insert for users based on user_id" ON "public"."comments"
FOR INSERT TO "authenticated"
WITH CHECK (
  (SELECT "auth"."uid"() = "comments"."author_uid")
  AND (NULLIF("body", '') IS NOT NULL OR NULLIF("gif", '') IS NOT NULL)
  AND EXISTS (
    SELECT 1 FROM "public"."posts" "p"
    WHERE "p"."id" = "comments"."parent_post_id"
  )
);

-- Post likes (UPDATE covers the ON CONFLICT DO UPDATE path of change_post_likes)
DROP POLICY IF EXISTS "Enable insert for users based on user_id" ON "public"."post_likes";

CREATE POLICY "Enable insert for users based on user_id" ON "public"."post_likes"
FOR INSERT TO "authenticated"
WITH CHECK (
  (SELECT "auth"."uid"()) = "user_uid"
  AND EXISTS (
    SELECT 1 FROM "public"."posts" "p"
    WHERE "p"."id" = "post_likes"."post_id"
  )
);

DROP POLICY IF EXISTS "Enable update for users based on uid" ON "public"."post_likes";

CREATE POLICY "Enable update for users based on uid" ON "public"."post_likes"
FOR UPDATE
USING ((SELECT "auth"."uid"()) = "user_uid")
WITH CHECK (
  (SELECT "auth"."uid"()) = "user_uid"
  AND EXISTS (
    SELECT 1 FROM "public"."posts" "p"
    WHERE "p"."id" = "post_likes"."post_id"
  )
);

-- Comment likes
DROP POLICY IF EXISTS "insert comment likes" ON "public"."comment_likes";

CREATE POLICY "insert comment likes" ON "public"."comment_likes"
FOR INSERT TO "authenticated"
WITH CHECK (
  "user_uid" = (SELECT "auth"."uid"())
  AND EXISTS (
    SELECT 1 FROM "public"."comments" "c"
    WHERE "c"."id" = "comment_likes"."comment_id"
  )
);

DROP POLICY IF EXISTS "update based on uid" ON "public"."comment_likes";

CREATE POLICY "update based on uid" ON "public"."comment_likes"
FOR UPDATE TO "authenticated"
USING ("user_uid" = (SELECT "auth"."uid"()))
WITH CHECK (
  "user_uid" = (SELECT "auth"."uid"())
  AND EXISTS (
    SELECT 1 FROM "public"."comments" "c"
    WHERE "c"."id" = "comment_likes"."comment_id"
  )
);

-- Poll votes
DROP POLICY IF EXISTS "Enable insert for users based on user_id" ON "public"."poll_votes";

CREATE POLICY "Enable insert for users based on user_id" ON "public"."poll_votes"
FOR INSERT
WITH CHECK (
  (SELECT "auth"."uid"()) = "user_uid"
  AND EXISTS (
    SELECT 1 FROM "public"."posts" "p"
    WHERE "p"."id" = "poll_votes"."post_id"
  )
);

-- Ekos: no reposting a post whose author is blocked either way. A posts
-- policy can't query posts itself (infinite recursion), hence the helper.
CREATE OR REPLACE FUNCTION "public"."is_blocked_with_post_author"("p_post_id" bigint)
RETURNS boolean
LANGUAGE "sql" STABLE
SECURITY DEFINER
SET "search_path" TO ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.posts p
    JOIN public.blocked b
      ON (b.source_uid = (SELECT auth.uid()) AND b.target_uid = p.author_uid)
      OR (b.source_uid = p.author_uid AND b.target_uid = (SELECT auth.uid()))
    WHERE p.id = p_post_id
  );
$$;

ALTER FUNCTION "public"."is_blocked_with_post_author"("p_post_id" bigint) OWNER TO "postgres";
REVOKE ALL ON FUNCTION "public"."is_blocked_with_post_author"("p_post_id" bigint) FROM PUBLIC, "anon";
GRANT EXECUTE ON FUNCTION "public"."is_blocked_with_post_author"("p_post_id" bigint) TO "authenticated", "service_role";

DROP POLICY IF EXISTS "Enable insert for users based on user_id" ON "public"."posts";

CREATE POLICY "Enable insert for users based on user_id" ON "public"."posts"
FOR INSERT
WITH CHECK (
  (SELECT "auth"."uid"()) = "author_uid"
  AND (
    "ekoed_id" IS NULL
    OR NOT "public"."is_blocked_with_post_author"("ekoed_id")
  )
);

-- Follows
DROP POLICY IF EXISTS "insert follows where you are source" ON "public"."following";

CREATE POLICY "insert follows where you are source" ON "public"."following"
FOR INSERT TO "authenticated"
WITH CHECK (
  (SELECT "auth"."uid"()) = "source_uid"
  AND NOT EXISTS (
    SELECT 1 FROM "public"."blocked" "b"
    WHERE
      ("b"."source_uid" = "following"."source_uid" AND "b"."target_uid" = "following"."target_uid")
      OR ("b"."source_uid" = "following"."target_uid" AND "b"."target_uid" = "following"."source_uid")
  )
);

CREATE OR REPLACE FUNCTION "public"."change_follow_state"("p_uid" "uuid", "p_is_follow" boolean)
RETURNS void
LANGUAGE "plpgsql"
SET "search_path" TO ''
AS $$
DECLARE
  v_uid UUID := auth.uid();
BEGIN
  -- Ensure the user is actually authenticated
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;
  IF p_is_follow THEN
    IF EXISTS (
      SELECT 1 FROM public.blocked b
      WHERE (b.source_uid = v_uid AND b.target_uid = p_uid)
         OR (b.source_uid = p_uid AND b.target_uid = v_uid)
    ) THEN
      RAISE EXCEPTION 'blocked';
    END IF;
    INSERT INTO public.following (source_uid, target_uid)
    VALUES (v_uid, p_uid)
    ON CONFLICT DO NOTHING;
    PERFORM public.log_follow_activity(v_uid, p_uid, 'follow'::public."ACTIVITY_TYPE");
  ELSE
    -- Unfollow logic
    DELETE FROM public.following
    WHERE source_uid = v_uid AND target_uid = p_uid;
  END IF;
END;
$$;

-- Blocking removes follows in both directions. Otherwise the blocked user
-- keeps following the blocker (hidden by RLS) and notify-user, which reads
-- followers as service_role, still pushes the blocker's new posts to them.
-- SECURITY DEFINER because the following SELECT policy hides these rows from
-- both parties once the block exists.
CREATE OR REPLACE FUNCTION "public"."remove_follows_on_block"()
RETURNS "trigger"
LANGUAGE "plpgsql"
SECURITY DEFINER
SET "search_path" TO ''
AS $$
BEGIN
  DELETE FROM public.following f
  WHERE (f.source_uid = NEW.source_uid AND f.target_uid = NEW.target_uid)
     OR (f.source_uid = NEW.target_uid AND f.target_uid = NEW.source_uid);
  RETURN NULL;
END;
$$;

ALTER FUNCTION "public"."remove_follows_on_block"() OWNER TO "postgres";
REVOKE ALL ON FUNCTION "public"."remove_follows_on_block"() FROM PUBLIC, "anon", "authenticated";

CREATE OR REPLACE TRIGGER "on_block_remove_follows"
AFTER INSERT ON "public"."blocked"
FOR EACH ROW EXECUTE FUNCTION "public"."remove_follows_on_block"();

-- Clean up follows between users who were already blocked
DELETE FROM "public"."following" "f"
USING "public"."blocked" "b"
WHERE ("f"."source_uid" = "b"."source_uid" AND "f"."target_uid" = "b"."target_uid")
   OR ("f"."source_uid" = "b"."target_uid" AND "f"."target_uid" = "b"."source_uid");

-- ---------------------------------------------------------------------------
-- 3. Notifications: drop activity between blocked users before it's stored.
--    Covers log_comment_activity, log_post_activity (mentions),
--    log_eko_activity and log_follow_activity. Returning NULL also skips the
--    AFTER INSERT on_activity_creation push trigger.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION "public"."skip_blocked_activity"()
RETURNS "trigger"
LANGUAGE "plpgsql"
SECURITY DEFINER
SET "search_path" TO ''
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.blocked b
    WHERE (b.source_uid = NEW.source_uid AND b.target_uid = NEW.target_uid)
       OR (b.source_uid = NEW.target_uid AND b.target_uid = NEW.source_uid)
  ) THEN
    RETURN NULL;
  END IF;
  RETURN NEW;
END;
$$;

ALTER FUNCTION "public"."skip_blocked_activity"() OWNER TO "postgres";
REVOKE ALL ON FUNCTION "public"."skip_blocked_activity"() FROM PUBLIC, "anon", "authenticated";

CREATE OR REPLACE TRIGGER "skip_blocked_activity"
BEFORE INSERT ON "public"."activity"
FOR EACH ROW EXECUTE FUNCTION "public"."skip_blocked_activity"();

-- Hide activity from before the block (it comes back if they unblock)
CREATE OR REPLACE FUNCTION "public"."paginated_activities"(
  "p_limit" integer,
  "p_last_time" timestamp with time zone DEFAULT NULL::timestamp with time zone,
  "p_last_id" bigint DEFAULT NULL::bigint
) RETURNS TABLE(
  "id" bigint,
  "created_at" timestamp with time zone,
  "source_uid" "uuid",
  "post_id" bigint,
  "comment_id" bigint,
  "type" "text"
)
LANGUAGE "sql" STABLE
SET "search_path" TO ''
AS $$
  SELECT id, created_at, source_uid, post_id, comment_id, type
  FROM public.activity as p
  WHERE (p_last_time IS NULL OR (p.created_at, p.id) < (p_last_time, p_last_id))
    AND ((SELECT auth.uid()) = p.target_uid)
    AND NOT EXISTS (
      SELECT 1 FROM public.blocked b
      WHERE (b.source_uid = (SELECT auth.uid()) AND b.target_uid = p.source_uid)
         OR (b.source_uid = p.source_uid AND b.target_uid = (SELECT auth.uid()))
    )
  ORDER BY p.created_at DESC, p.id DESC
  LIMIT p_limit;
$$;

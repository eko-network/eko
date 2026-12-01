-- Users the caller has blocked, for the blocked accounts settings page.
-- get_user_by_id hides blocked users, so this returns the profile columns
-- directly and the client seeds its user pool from them.
CREATE OR REPLACE FUNCTION "public"."paginated_blocked_users" (
  "p_limit" integer,
  "p_last_uid" "uuid" DEFAULT NULL::"uuid"
) RETURNS TABLE (
  "id" "uuid",
  "username" "text",
  "name" "text",
  "profile_picture" "text",
  "bio" "text",
  "is_verified" boolean
) LANGUAGE "sql" STABLE
SET
  "search_path" TO '' AS $$
  SELECT u.id, u.username, u.name, u.profile_picture, u.bio, u.is_verified
  FROM public.blocked b
  JOIN public.users u ON u.id = b.target_uid
  WHERE
    b.source_uid = (SELECT auth.uid())
    AND (p_last_uid IS NULL OR b.target_uid < p_last_uid)
  ORDER BY b.target_uid DESC
  LIMIT p_limit;
$$;

ALTER FUNCTION "public"."paginated_blocked_users" (
  "p_limit" integer,
  "p_last_uid" "uuid"
) OWNER TO "postgres";

REVOKE ALL ON FUNCTION "public"."paginated_blocked_users" (
  "p_limit" integer,
  "p_last_uid" "uuid"
) FROM PUBLIC;

GRANT ALL ON FUNCTION "public"."paginated_blocked_users" (
  "p_limit" integer,
  "p_last_uid" "uuid"
) TO "authenticated";

GRANT ALL ON FUNCTION "public"."paginated_blocked_users" (
  "p_limit" integer,
  "p_last_uid" "uuid"
) TO "service_role";

CREATE OR REPLACE FUNCTION public.get_sitemap_entries()
RETURNS json
LANGUAGE plpgsql
SECURITY DEFINER
AS $function$
DECLARE
  v_stars JSON;
  v_bytes JSON;
  v_rewards JSON;
  v_result JSON;
BEGIN
  SELECT json_agg(
    json_build_object(
      'star_name', s.star_name,
      'updated_at', s.updated_at
    )
  )
  INTO v_stars
  FROM stars s
  WHERE s.email_verified = true
    AND s.star_name IS NOT NULL
    AND LENGTH(TRIM(s.star_name)) > 0;

  SELECT json_agg(
    json_build_object(
      'id', b.id,
      'title', b.title,
      'updated_at', b.updated_at
    )
  )
  INTO v_bytes
  FROM bytes b
  WHERE b.is_active = true;

  SELECT json_agg(
    json_build_object(
      'id', r.id,
      'title', r.title,
      'updated_at', r.updated_at
    )
  )
  INTO v_rewards
  FROM rewards r
  WHERE r.is_active = true;

  v_result := json_build_object(
    'success', true,
    'data', json_build_object(
      'stars', COALESCE(v_stars, '[]'::json),
      'bytes', COALESCE(v_bytes, '[]'::json),
      'rewards', COALESCE(v_rewards, '[]'::json)
    )
  );

  RETURN v_result;

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$

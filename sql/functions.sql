CREATE OR REPLACE FUNCTION public.spend_stardust(p_user_id uuid, p_amount integer)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 THEN
    RETURN json_build_object('success', false, 'error', 'Invalid amount');
  END IF;

  SELECT * INTO v_user FROM stars WHERE id = p_user_id;
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'User not found');
  END IF;

  IF COALESCE(v_user.stardust, 0) < p_amount THEN
    RETURN json_build_object('success', false, 'error', 'Insufficient stardust');
  END IF;

  UPDATE stars
  SET stardust = COALESCE(stardust, 0) - p_amount,
      updated_at = NOW()
  WHERE id = p_user_id;

  RETURN json_build_object('success', true, 'stardust', (COALESCE(v_user.stardust, 0) - p_amount));
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.update_star_profile(p_user_id uuid, p_star_name text, p_display_name text, p_bio text, p_avatar text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_trimmed_username TEXT;
BEGIN
  SELECT * INTO v_user FROM stars WHERE id = p_user_id;
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'User not found');
  END IF;

  -- Validate username
  v_trimmed_username := trim(p_star_name);
  IF v_trimmed_username IS NULL OR length(v_trimmed_username) < 2 OR length(v_trimmed_username) > 20 THEN
    RETURN json_build_object('success', false, 'error', 'Username must be 2-20 characters');
  END IF;
  IF v_trimmed_username !~ '^[A-Za-z0-9_]+$' THEN
    RETURN json_build_object('success', false, 'error', 'Username may only contain letters, numbers, and underscores');
  END IF;

  -- Validate display name and bio lengths
  IF p_display_name IS NULL OR length(trim(p_display_name)) = 0 OR length(p_display_name) > 50 THEN
    RETURN json_build_object('success', false, 'error', 'Display name is required and must be <= 50 characters');
  END IF;
  IF p_bio IS NOT NULL AND length(p_bio) > 150 THEN
    RETURN json_build_object('success', false, 'error', 'Bio must be <= 150 characters');
  END IF;

  -- Enforce username uniqueness excluding current user
  IF EXISTS (
    SELECT 1 FROM stars s
    WHERE lower(s.star_name) = lower(v_trimmed_username)
      AND s.id <> p_user_id
  ) THEN
    RETURN json_build_object('success', false, 'error', 'Username is already taken');
  END IF;

  UPDATE stars
  SET star_name = v_trimmed_username,
      display_name = p_display_name,
      bio = p_bio,
      avatar = p_avatar,
      updated_at = NOW()
  WHERE id = p_user_id;

  RETURN json_build_object('success', true);
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.set_display_name_default()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- On insert, if display_name missing/blank, default to star_name
    IF NEW.display_name IS NULL OR length(trim(NEW.display_name)) = 0 THEN
      NEW.display_name := NEW.star_name;
    END IF;
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    -- If star_name changes, propagate to display_name only if it wasn't customized
    IF NEW.star_name IS DISTINCT FROM OLD.star_name
       AND (OLD.display_name IS NULL OR length(trim(OLD.display_name)) = 0 OR OLD.display_name = OLD.star_name)
       AND (NEW.display_name IS NULL OR NEW.display_name = OLD.display_name) THEN
      NEW.display_name := NEW.star_name;
    END IF;
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION public.get_user_participating_bytes(p_star_id uuid, p_status participant_status DEFAULT NULL::participant_status, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_bytes JSON;
BEGIN
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  SELECT json_agg(
    json_build_object(
      'id', b.id,
      'title', b.title,
      'description', b.description,
      'type', b.type,
      'category', b.category,
      'difficulty', b.difficulty,
      'stardust_reward', b.stardust_reward,
      'estimated_duration_minutes', b.estimated_duration_minutes,
      'max_participants', b.max_participants,
      'current_participants', b.current_participants,
      'requires_proof', b.requires_proof,
      'duration_days', b.duration_days,
      'expires_at', b.expires_at,
      'preview_image_url', b.preview_image_url,
      'created_at', b.created_at,
      'creator', json_build_object(
        'star_name', s.star_name,
        'display_name', s.display_name,
        'avatar', s.avatar,
        'is_verified', s.is_verified
      ),
      'participation', json_build_object(
        'id', bp.id,
        'status', bp.status,
        'joined_at', bp.joined_at,
        'completed_at', bp.completed_at,
        'current_proof_count', bp.current_proof_count,
        'required_proof_count', bp.required_proof_count,
        'stardust_earned', bp.stardust_earned,
        'progress_percentage', CASE 
          WHEN bp.required_proof_count > 0 THEN 
            (bp.current_proof_count::float / bp.required_proof_count::float * 100)::integer
          ELSE 0
        END
      )
    ) ORDER BY bp.joined_at DESC
  ) INTO v_bytes
  FROM byte_participants bp
  JOIN bytes b ON bp.byte_id = b.id
  JOIN stars s ON b.creator_id = s.id
  WHERE bp.star_id = p_star_id
    AND (p_status IS NULL OR bp.status = p_status)
    AND b.is_active = true
  LIMIT p_limit OFFSET p_offset;
  
  RETURN json_build_object(
    'success', true,
    'bytes', COALESCE(v_bytes, '[]'::json)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_homepage_bytes(p_type_filter text DEFAULT 'all'::text, p_total_bytes integer DEFAULT 50, p_user_id uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_type byte_type;
  v_collections JSON := '[]'::json;
  v_mixed_bytes JSON := '[]'::json;
  v_rewards JSON := '[]'::json;
  v_hot_limit INTEGER;
  v_highest_limit INTEGER;
  v_latest_limit INTEGER;
  v_following_limit INTEGER;
  v_embedding_limit INTEGER;
BEGIN
  -- Normalize filter
  IF lower(p_type_filter) IN ('physical','digital') THEN
    v_type := lower(p_type_filter)::byte_type;
  ELSE
    v_type := NULL;
  END IF;

  -- Calculate limits based on percentages
  v_hot_limit := CEIL(p_total_bytes * 0.15)::INTEGER;        -- 15% hot
  v_highest_limit := CEIL(p_total_bytes * 0.15)::INTEGER;    -- 15% highest rewards
  v_latest_limit := CEIL(p_total_bytes * 0.15)::INTEGER;     -- 15% latest
  v_following_limit := CEIL(p_total_bytes * 0.30)::INTEGER;  -- 30% from followings
  v_embedding_limit := (p_total_bytes - v_hot_limit - v_highest_limit - v_latest_limit - v_following_limit)::INTEGER; -- remaining for embedding

  -- Ensure embedding_limit is at least 1 if we have remaining bytes
  IF v_embedding_limit < 1 AND (v_hot_limit + v_highest_limit + v_latest_limit + v_following_limit) < p_total_bytes THEN
    v_embedding_limit := 1;
  END IF;

  -- Top collections by total participants across active bytes
  WITH agg AS (
    SELECT b.collection_id,
           SUM(COALESCE(b.current_participants, 0)) AS total_participants,
           COUNT(*) AS bytes_count
    FROM bytes b
    WHERE b.is_active IS TRUE
      AND b.collection_id IS NOT NULL
      AND (v_type IS NULL OR b.type = v_type)
    GROUP BY b.collection_id
  ), topc AS (
    SELECT a.*, c.title, c.image_url
    FROM agg a
    JOIN byte_collections c ON c.id = a.collection_id
    WHERE c.is_public IS TRUE
    ORDER BY a.total_participants DESC NULLS LAST
    LIMIT 10
  )
  SELECT COALESCE(json_agg(json_build_object(
      'id', collection_id,
      'title', title,
      'image_url', image_url,
      'total_participants', total_participants,
      'bytes_count', bytes_count
  )), '[]'::json)
  INTO v_collections
  FROM topc;

  -- Create mixed bytes feed with priority system
  WITH 
  -- Hot bytes (most participants)
  hot_bytes AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, s.is_premium, s.level,
           'hot' AS source_type, 1 AS priority
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.current_participants DESC NULLS LAST, b.created_at DESC
    LIMIT v_hot_limit
  ),
  -- Highest rewards
  highest_bytes AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, s.is_premium, s.level,
           'highest' AS source_type, 2 AS priority
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
      AND b.id NOT IN (SELECT id FROM hot_bytes)
    ORDER BY b.stardust_reward DESC NULLS LAST, b.created_at DESC
    LIMIT v_highest_limit
  ),
  -- Latest bytes
  latest_bytes AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, s.is_premium, s.level,
           'latest' AS source_type, 3 AS priority
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
      AND b.id NOT IN (SELECT id FROM hot_bytes UNION SELECT id FROM highest_bytes)
    ORDER BY b.created_at DESC
    LIMIT v_latest_limit
  ),
  -- Following bytes (if user_id provided)
  following_bytes AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, s.is_premium, s.level,
           'following' AS source_type, 4 AS priority
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN star_follows sf ON sf.following_id = b.creator_id AND sf.follower_id = p_user_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
      AND (p_user_id IS NULL OR sf.id IS NOT NULL)
      AND b.id NOT IN (
        SELECT id FROM hot_bytes 
        UNION SELECT id FROM highest_bytes 
        UNION SELECT id FROM latest_bytes
      )
    ORDER BY b.created_at DESC
    LIMIT v_following_limit
  ),
  -- Embedding-based bytes using cosine similarity with user's profile and previous interactions
  embedding_bytes AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, s.is_premium, s.level,
           'embedding' AS source_type, 5 AS priority
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN stars us ON us.id = p_user_id -- user's star profile for embedding similarity
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
      AND b.id NOT IN (
        SELECT id FROM hot_bytes 
        UNION SELECT id FROM highest_bytes 
        UNION SELECT id FROM latest_bytes
        UNION SELECT id FROM following_bytes
      )
    ORDER BY 
      CASE 
        WHEN p_user_id IS NOT NULL AND us.embedding IS NOT NULL AND b.embedding IS NOT NULL THEN
          (1 - (us.embedding <=> b.embedding)) -- order by similarity score descending
        ELSE RANDOM() -- fallback to random for users without embeddings
      END DESC,
      b.created_at DESC
    LIMIT v_embedding_limit
  ),
  -- Combine all with priority
  all_bytes AS (
    SELECT * FROM hot_bytes
    UNION ALL SELECT * FROM highest_bytes
    UNION ALL SELECT * FROM latest_bytes
    UNION ALL SELECT * FROM following_bytes
    UNION ALL SELECT * FROM embedding_bytes
  ),
  -- Final selection with shuffling while respecting priority
  final_bytes AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY source_type ORDER BY RANDOM()) as rn
    FROM all_bytes
    ORDER BY priority, rn
    LIMIT p_total_bytes
  )
  SELECT COALESCE(json_agg(json_build_object(
    'id', id,
    'title', title,
    'created_at', created_at,
    'star_name', star_name,
    'display_name', display_name,
    'avatar', avatar,
    'is_premium', is_premium,
    'level', level,
    'current_participants', current_participants,
    'stardust_reward', stardust_reward,
    'preview_image_url', preview_image_url,
    'byte_type', type,
    'byte_difficulty', difficulty,
    'byte_category', category,
    'estimated_duration_minutes', estimated_duration_minutes,
    'required_proofs_count', required_proofs_count,
    'recurrence_type', recurrence_type,
    'duration_days', duration_days,
    'source_type', source_type,
    'description', description,
    'is_active', is_active,
    'max_participants', max_participants,
    'auto_approve', auto_approve,
    'requires_proof', requires_proof,
    'proof_instructions', proof_instructions,
    'is_featured', is_featured,
    'completions_count', completions_count,
    'bonus_stardust', bonus_stardust,
    'max_bonus_recipients', max_bonus_recipients,
    'bonus_recipients_count', bonus_recipients_count,
    'custom_recurrence_days', custom_recurrence_days,
    'expires_at', expires_at,
    'tags', tags,
    'collection_id', collection_id
  ) ORDER BY priority, rn), '[]'::json)
  INTO v_mixed_bytes
  FROM final_bytes;

  -- Rewards banner/items (reuse existing helper function)
  SELECT COALESCE((get_rewards(12, 0, true) -> 'items'), '[]'::json)
  INTO v_rewards;

  RETURN json_build_object(
    'success', true,
    'collections', v_collections,
    'bytes', v_mixed_bytes,
    'rewards', v_rewards
  );
EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.accept_byte_challenge(p_byte_id uuid, p_star_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_byte RECORD;
  v_participation_id UUID;
BEGIN
  -- Get byte details and validate
  SELECT * INTO v_byte FROM bytes WHERE id = p_byte_id AND is_active = true;
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found or inactive');
  END IF;
  
  -- Check if byte has expired
  IF v_byte.expires_at IS NOT NULL AND v_byte.expires_at < NOW() THEN
    RETURN json_build_object('success', false, 'error', 'Byte has expired');
  END IF;
  
  -- Check if user already participating
  IF EXISTS (SELECT 1 FROM byte_participants WHERE byte_id = p_byte_id AND star_id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Already participating in this byte');
  END IF;
  
  -- Check if byte has reached max participants
  IF v_byte.max_participants IS NOT NULL THEN
    IF (SELECT COUNT(*) FROM byte_participants WHERE byte_id = p_byte_id AND status = 'active') >= v_byte.max_participants THEN
      RETURN json_build_object('success', false, 'error', 'Byte has reached maximum participants');
    END IF;
  END IF;
  
  -- Check if user exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  -- Add user to byte participants
  INSERT INTO byte_participants (
    byte_id, 
    star_id, 
    status, 
    required_proof_count
  ) VALUES (
    p_byte_id, 
    p_star_id, 
    'active', 
    v_byte.required_proofs_count
  ) RETURNING id INTO v_participation_id;
  
  -- Update byte's current participants count
  UPDATE bytes 
  SET current_participants = current_participants + 1
  WHERE id = p_byte_id;
  
  RETURN json_build_object(
    'success', true, 
    'message', 'Successfully joined the byte challenge!',
    'participation_id', v_participation_id
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_byte(p_creator_id uuid, p_title text, p_description text, p_type byte_type, p_category byte_category, p_difficulty byte_difficulty DEFAULT 'medium'::byte_difficulty, p_stardust_reward integer DEFAULT 10, p_estimated_duration_minutes integer DEFAULT 30, p_max_participants integer DEFAULT NULL::integer, p_requires_proof boolean DEFAULT true, p_auto_approve boolean DEFAULT false, p_proof_instructions text DEFAULT NULL::text, p_required_proofs_count integer DEFAULT 1, p_tags text[] DEFAULT '{}'::text[], p_duration_days integer DEFAULT 7, p_expires_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_preview_image_url text[] DEFAULT '{}'::text[])
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_byte_id UUID;
BEGIN
  -- Validate inputs
  IF p_title IS NULL OR trim(p_title) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Title cannot be empty');
  END IF;
  
  IF p_description IS NULL OR trim(p_description) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Description cannot be empty');
  END IF;
  
  IF p_stardust_reward < 0 THEN
    RETURN json_build_object('success', false, 'error', 'Stardust reward cannot be negative');
  END IF;
  
  IF p_required_proofs_count < 0 THEN
    RETURN json_build_object('success', false, 'error', 'Required proofs count cannot be negative');
  END IF;
  
  -- Check if creator exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_creator_id) THEN
    RETURN json_build_object('success', false, 'error', 'Creator not found');
  END IF;
  
  -- Insert new byte
  INSERT INTO bytes (
    creator_id,
    title,
    description,
    type,
    category,
    difficulty,
    stardust_reward,
    estimated_duration_minutes,
    max_participants,
    requires_proof,
    auto_approve,
    proof_instructions,
    required_proofs_count,
    tags,
    duration_days,
    expires_at,
    preview_image_url
  ) VALUES (
    p_creator_id,
    trim(p_title),
    trim(p_description),
    p_type,
    p_category,
    p_difficulty,
    p_stardust_reward,
    p_estimated_duration_minutes,
    p_max_participants,
    p_requires_proof,
    p_auto_approve,
    p_proof_instructions,
    p_required_proofs_count,
    p_tags,
    p_duration_days,
    p_expires_at,
    p_preview_image_url
  ) RETURNING id INTO v_byte_id;
  
  -- Update creator's byte count
  UPDATE stars 
  SET total_bytes_created = total_bytes_created + 1
  WHERE id = p_creator_id;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Byte created successfully!',
    'byte_id', v_byte_id
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.debug_star_follows(p_star_id uuid DEFAULT NULL::uuid, p_starname text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_star RECORD;
  v_debug_info JSON;
BEGIN
  -- Find the star by id or starname
  SELECT * INTO v_star FROM stars WHERE (id = p_star_id OR star_name = p_starname) LIMIT 1;
  IF v_star IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;

  -- Debug info about follows
  SELECT json_build_object(
    'star_id', v_star.id,
    'star_name', v_star.star_name,
    'total_follows_as_follower', (
      SELECT COUNT(*) FROM star_follows WHERE follower_id = v_star.id
    ),
    'total_follows_as_following', (
      SELECT COUNT(*) FROM star_follows WHERE following_id = v_star.id
    ),
    'followers_raw', (
      SELECT json_agg(sf) FROM star_follows sf WHERE sf.following_id = v_star.id
    ),
    'following_raw', (
      SELECT json_agg(sf) FROM star_follows sf WHERE sf.follower_id = v_star.id
    ),
    'all_star_follows', (
      SELECT json_agg(sf) FROM star_follows sf LIMIT 10
    )
  ) INTO v_debug_info;

  RETURN json_build_object(
    'success', true,
    'debug', v_debug_info
  );
END;
$function$


CREATE OR REPLACE FUNCTION public.vector_lt(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_lt$function$


CREATE OR REPLACE FUNCTION public.vector_le(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_le$function$


CREATE OR REPLACE FUNCTION public.vector_eq(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_eq$function$


CREATE OR REPLACE FUNCTION public.vector_ne(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_ne$function$


CREATE OR REPLACE FUNCTION public.vector_ge(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_ge$function$


CREATE OR REPLACE FUNCTION public.vector_gt(vector, vector)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_gt$function$


CREATE OR REPLACE FUNCTION public.vector_cmp(vector, vector)
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_cmp$function$


CREATE OR REPLACE FUNCTION public.vector_l2_squared_distance(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_l2_squared_distance$function$


CREATE OR REPLACE FUNCTION public.vector_negative_inner_product(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_negative_inner_product$function$


CREATE OR REPLACE FUNCTION public.vector_spherical_distance(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_spherical_distance$function$


CREATE OR REPLACE FUNCTION public.vector_accum(double precision[], vector)
 RETURNS double precision[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_accum$function$


CREATE OR REPLACE FUNCTION public.vector_avg(double precision[])
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_avg$function$


CREATE OR REPLACE FUNCTION public.vector_combine(double precision[], double precision[])
 RETURNS double precision[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_combine$function$


CREATE OR REPLACE FUNCTION public.vector(vector, integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector$function$


CREATE OR REPLACE FUNCTION public.array_to_vector(integer[], integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_vector$function$


CREATE OR REPLACE FUNCTION public.array_to_vector(real[], integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_vector$function$


CREATE OR REPLACE FUNCTION public.array_to_vector(double precision[], integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_vector$function$


CREATE OR REPLACE FUNCTION public.test_star_follows()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
	RETURN json_build_object(
		'total_follows', (SELECT COUNT(*) FROM star_follows),
		'sample_follows', (SELECT json_agg(sf) FROM (SELECT * FROM star_follows LIMIT 5) sf)
	);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_simple_byte(p_creator_id uuid, p_title text, p_description text, p_type byte_type, p_category byte_category)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_byte_id UUID;
BEGIN
  -- Validate creator exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_creator_id) THEN
    RETURN json_build_object('success', false, 'error', 'Creator not found');
  END IF;
  
  -- Create the byte
  INSERT INTO bytes (creator_id, title, description, type, category)
  VALUES (p_creator_id, p_title, p_description, p_type, p_category)
  RETURNING id INTO v_byte_id;
  
  -- Update creator's byte count
  UPDATE stars 
  SET total_bytes_created = total_bytes_created + 1
  WHERE id = p_creator_id;
  
  RETURN json_build_object(
    'success', true,
    'byte_id', v_byte_id,
    'message', 'Byte created successfully!'
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.hnsw_bit_support(internal)
 RETURNS internal
 LANGUAGE c
AS '$libdir/vector', $function$hnsw_bit_support$function$


CREATE OR REPLACE FUNCTION public.hnsw_sparsevec_support(internal)
 RETURNS internal
 LANGUAGE c
AS '$libdir/vector', $function$hnsw_sparsevec_support$function$


CREATE OR REPLACE FUNCTION public.array_to_vector(numeric[], integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_vector$function$


CREATE OR REPLACE FUNCTION public.vector_to_float4(vector, integer, boolean)
 RETURNS real[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_to_float4$function$


CREATE OR REPLACE FUNCTION public.ivfflathandler(internal)
 RETURNS index_am_handler
 LANGUAGE c
AS '$libdir/vector', $function$ivfflathandler$function$


CREATE OR REPLACE FUNCTION public.hnswhandler(internal)
 RETURNS index_am_handler
 LANGUAGE c
AS '$libdir/vector', $function$hnswhandler$function$


CREATE OR REPLACE FUNCTION public.ivfflat_halfvec_support(internal)
 RETURNS internal
 LANGUAGE c
AS '$libdir/vector', $function$ivfflat_halfvec_support$function$


CREATE OR REPLACE FUNCTION public.ivfflat_bit_support(internal)
 RETURNS internal
 LANGUAGE c
AS '$libdir/vector', $function$ivfflat_bit_support$function$


CREATE OR REPLACE FUNCTION public.hnsw_halfvec_support(internal)
 RETURNS internal
 LANGUAGE c
AS '$libdir/vector', $function$hnsw_halfvec_support$function$


CREATE OR REPLACE FUNCTION public.halfvec_in(cstring, oid, integer)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_in$function$


CREATE OR REPLACE FUNCTION public.halfvec_out(halfvec)
 RETURNS cstring
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_out$function$


CREATE OR REPLACE FUNCTION public.halfvec_typmod_in(cstring[])
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_typmod_in$function$


CREATE OR REPLACE FUNCTION public.halfvec_recv(internal, oid, integer)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_recv$function$


CREATE OR REPLACE FUNCTION public.halfvec_send(halfvec)
 RETURNS bytea
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_send$function$


CREATE OR REPLACE FUNCTION public.get_user_stats(p_star_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_stats RECORD;
  v_active_participations INTEGER;
  v_created_bytes INTEGER;
BEGIN
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  -- Get basic star stats
  SELECT 
    total_bytes_completed,
    total_bytes_created,
    stardust,
    current_streak,
    longest_streak
  INTO v_stats
  FROM stars 
  WHERE id = p_star_id;
  
  -- Get active participations count
  SELECT COUNT(*) INTO v_active_participations
  FROM byte_participants
  WHERE star_id = p_star_id AND status = 'active';
  
  -- Get created bytes count
  SELECT COUNT(*) INTO v_created_bytes
  FROM bytes
  WHERE creator_id = p_star_id AND is_active = true;
  
  RETURN json_build_object(
    'success', true,
    'stats', json_build_object(
      'active_participations', v_active_participations,
      'created_bytes', v_created_bytes,
      'completed_bytes', v_stats.total_bytes_completed,
      'total_stardust', v_stats.stardust,
      'current_streak', v_stats.current_streak,
      'longest_streak', v_stats.longest_streak
    )
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_reward(p_lister_id uuid, p_title text, p_description text, p_price integer, p_type reward_type, p_image_url text[] DEFAULT NULL::text[], p_usage_type reward_usage_type DEFAULT 'single_use'::reward_usage_type, p_delivery_type reward_delivery DEFAULT 'code'::reward_delivery, p_delivery_data jsonb DEFAULT '[]'::jsonb, p_delivery_instructions text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_reward_id UUID;
  v_result JSON;
BEGIN
  -- Validate lister exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_lister_id) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Lister not found'
    );
  END IF;

  -- Validate price
  IF p_price <= 0 THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Price must be greater than 0'
    );
  END IF;

  -- Validate delivery data structure
  IF jsonb_typeof(p_delivery_data) != 'array' THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Delivery data must be an array'
    );
  END IF;

  -- Validate delivery data contains appropriate fields for delivery type
  IF p_delivery_type = 'code' AND NOT jsonb_path_exists(p_delivery_data, '$[*] ? (@.code != null)') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Code delivery type requires at least one delivery_data entry with a code field'
    );
  END IF;

  IF p_delivery_type = 'link' AND NOT jsonb_path_exists(p_delivery_data, '$[*] ? (@.link != null)') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Link delivery type requires at least one delivery_data entry with a link field'
    );
  END IF;

  IF p_delivery_type = 'fetch' AND NOT jsonb_path_exists(p_delivery_data, '$[*] ? (@.fetch != null)') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Fetch delivery type requires at least one delivery_data entry with a fetch field'
    );
  END IF;

  -- Create the reward
  INSERT INTO rewards (
    lister_id,
    title,
    description,
    price,
    type,
    image_url,
    usage_type,
    delivery_type,
    delivery_data,
    delivery_instructions
  ) VALUES (
    p_lister_id,
    p_title,
    p_description,
    p_price,
    p_type,
    p_image_url,
    p_usage_type,
    p_delivery_type,
    p_delivery_data,
    p_delivery_instructions
  ) RETURNING id INTO v_reward_id;

  RETURN json_build_object(
    'success', true,
    'message', 'Reward created successfully',
    'reward_id', v_reward_id
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Failed to create reward: ' || SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.get_enum_values(p_enum_name text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_values JSON;
BEGIN
  SELECT json_agg(enumlabel ORDER BY enumsortorder)
  INTO v_values
  FROM pg_enum e
  JOIN pg_type t ON e.enumtypid = t.oid
  WHERE t.typname = p_enum_name;

  RETURN json_build_object(
    'success', true,
    'values', COALESCE(v_values, '[]'::json)
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Failed to get enum values: ' || SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.manage_proof_approval(p_proof_id uuid, p_approver_star_id uuid, p_action text, p_byte_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_proof RECORD;
  v_byte RECORD;
  v_participant RECORD;
  v_approver_participation RECORD;
  v_can_approve BOOLEAN := FALSE;
BEGIN
  -- Validate action
  IF p_action NOT IN ('approve', 'reject') THEN
    RETURN json_build_object('success', false, 'error', 'Invalid action. Must be approve or reject');
  END IF;

  -- Get proof details
  SELECT bp.*, bpart.star_id as participant_star_id
  INTO v_proof
  FROM byte_proofs bp
  JOIN byte_participants bpart ON bp.participant_id = bpart.id
  WHERE bp.id = p_proof_id;

  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Proof not found');
  END IF;

  -- Get byte details
  SELECT * INTO v_byte FROM bytes WHERE id = p_byte_id;
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found');
  END IF;

  -- Check approval permissions
  -- Rule 1: Byte creator can approve any proof EXCEPT their own
  IF v_byte.creator_id = p_approver_star_id THEN
    -- Creator cannot approve their own proof
    IF v_proof.participant_star_id != v_byte.creator_id THEN
      v_can_approve := TRUE;
    END IF;
  
  -- Rule 2: If creator is participating, other participants can approve creator's proofs
  ELSE
    -- Check if creator is participating
    SELECT * INTO v_participant 
    FROM byte_participants 
    WHERE byte_id = p_byte_id AND star_id = v_byte.creator_id;
    
    IF FOUND THEN
      -- Creator is participating, check if the proof belongs to creator
      IF v_proof.participant_star_id = v_byte.creator_id THEN
        -- Check if approver is also a participant (and not the creator)
        SELECT * INTO v_approver_participation
        FROM byte_participants 
        WHERE byte_id = p_byte_id AND star_id = p_approver_star_id;
        
        IF FOUND THEN
          v_can_approve := TRUE;
        END IF;
      END IF;
    END IF;
  END IF;

  -- Check permissions
  IF NOT v_can_approve THEN
    RETURN json_build_object('success', false, 'error', 'You do not have permission to approve this proof');
  END IF;

  -- Update proof status
  IF p_action = 'approve' THEN
    UPDATE byte_proofs 
    SET 
      is_approved = TRUE,
      approved_at = NOW(),
      approved_by = p_approver_star_id
    WHERE id = p_proof_id;
    
    RETURN json_build_object(
      'success', true, 
      'message', 'Proof approved successfully',
      'action', 'approved'
    );
  ELSE
    UPDATE byte_proofs 
    SET 
      is_approved = FALSE,
      approved_at = NOW(),
      approved_by = p_approver_star_id
    WHERE id = p_proof_id;
    
    RETURN json_build_object(
      'success', true, 
      'message', 'Proof rejected successfully',
      'action', 'rejected'
    );
  END IF;

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_byte(p_creator_id uuid, p_title text, p_description text, p_type byte_type, p_category byte_category, p_difficulty byte_difficulty DEFAULT 'medium'::byte_difficulty, p_stardust_reward integer DEFAULT 10, p_bonus_stardust integer DEFAULT 10, p_max_bonus_recipients integer DEFAULT 10, p_estimated_duration_minutes integer DEFAULT 30, p_max_participants integer DEFAULT NULL::integer, p_requires_proof boolean DEFAULT true, p_auto_approve boolean DEFAULT false, p_proof_instructions text DEFAULT NULL::text, p_required_proofs_count integer DEFAULT 1, p_tags text[] DEFAULT NULL::text[], p_recurrence_type byte_recurrence DEFAULT 'once'::byte_recurrence, p_custom_recurrence_days integer DEFAULT NULL::integer, p_duration_days integer DEFAULT 7, p_expires_at timestamp with time zone DEFAULT NULL::timestamp with time zone, p_preview_image_url text[] DEFAULT NULL::text[])
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_byte_id UUID;
  v_result JSON;
BEGIN
  -- Validate creator exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_creator_id) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Creator not found'
    );
  END IF;

  -- Validate custom recurrence
  IF p_recurrence_type = 'custom' AND (p_custom_recurrence_days IS NULL OR p_custom_recurrence_days <= 0) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Custom recurrence requires valid custom_recurrence_days'
    );
  END IF;

  -- Validate required proofs count
  IF p_required_proofs_count < 1 THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Required proofs count must be at least 1'
    );
  END IF;

  -- Create the byte
  INSERT INTO bytes (
    creator_id,
    title,
    description,
    type,
    category,
    difficulty,
    stardust_reward,
    bonus_stardust,
    max_bonus_recipients,
    estimated_duration_minutes,
    max_participants,
    requires_proof,
    auto_approve,
    proof_instructions,
    required_proofs_count,
    tags,
    recurrence_type,
    custom_recurrence_days,
    duration_days,
    expires_at,
    preview_image_url
  ) VALUES (
    p_creator_id,
    p_title,
    p_description,
    p_type,
    p_category,
    p_difficulty,
    p_stardust_reward,
    p_bonus_stardust,
    p_max_bonus_recipients,
    p_estimated_duration_minutes,
    p_max_participants,
    p_requires_proof,
    p_auto_approve,
    p_proof_instructions,
    p_required_proofs_count,
    p_tags,
    p_recurrence_type,
    p_custom_recurrence_days,
    p_duration_days,
    p_expires_at,
    p_preview_image_url
  ) RETURNING id INTO v_byte_id;

  -- Update creator's byte count
  UPDATE stars 
  SET total_bytes_created = total_bytes_created + 1,
      updated_at = NOW()
  WHERE id = p_creator_id;

  -- Create initial byte instance if it's a recurring byte
  IF p_recurrence_type != 'once' AND p_recurrence_type != 'never' THEN
    INSERT INTO byte_instances (
      byte_id,
      instance_number,
      start_time,
      end_time
    ) VALUES (
      v_byte_id,
      1,
      NOW(),
      NOW() + INTERVAL '1 day' * p_duration_days
    );
  END IF;

  RETURN json_build_object(
    'success', true,
    'message', 'Byte created successfully',
    'byte_id', v_byte_id
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Failed to create byte: ' || SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.l2_distance(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_l2_distance$function$


CREATE OR REPLACE FUNCTION public.inner_product(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_inner_product$function$


CREATE OR REPLACE FUNCTION public.cosine_distance(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_cosine_distance$function$


CREATE OR REPLACE FUNCTION public.l1_distance(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_l1_distance$function$


CREATE OR REPLACE FUNCTION public.vector_dims(halfvec)
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_vector_dims$function$


CREATE OR REPLACE FUNCTION public.l2_norm(halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_l2_norm$function$


CREATE OR REPLACE FUNCTION public.l2_normalize(halfvec)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_l2_normalize$function$


CREATE OR REPLACE FUNCTION public.binary_quantize(halfvec)
 RETURNS bit
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_binary_quantize$function$


CREATE OR REPLACE FUNCTION public.subvector(halfvec, integer, integer)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_subvector$function$


CREATE OR REPLACE FUNCTION public.halfvec_add(halfvec, halfvec)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_add$function$


CREATE OR REPLACE FUNCTION public.halfvec_sub(halfvec, halfvec)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_sub$function$


CREATE OR REPLACE FUNCTION public.halfvec_mul(halfvec, halfvec)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_mul$function$


CREATE OR REPLACE FUNCTION public.halfvec_concat(halfvec, halfvec)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_concat$function$


CREATE OR REPLACE FUNCTION public.halfvec_lt(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_lt$function$


CREATE OR REPLACE FUNCTION public.compute_instance_stardust(p_base integer, p_difficulty byte_difficulty, p_type byte_type, p_participants integer)
 RETURNS integer
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_mul NUMERIC := 1.0;
  v_type_bonus NUMERIC := 1.0;
  v_part_bonus NUMERIC := 1.0;
BEGIN
  -- Difficulty multipliers
  v_mul := CASE p_difficulty
    WHEN 'easy' THEN 1.0
    WHEN 'medium' THEN 1.25
    WHEN 'hard' THEN 1.6
    WHEN 'extreme' THEN 2.2
    ELSE 1.0 END;

  -- Physical slightly higher
  v_type_bonus := CASE p_type WHEN 'physical' THEN 1.1 ELSE 1.0 END;

  -- Participants bonus: +1% per participant capped at +50%
  v_part_bonus := LEAST(1.0 + GREATEST(p_participants, 0) * 0.01, 1.5);

  RETURN CEIL(p_base * v_mul * v_type_bonus * v_part_bonus)::INTEGER;
END;
$function$


CREATE OR REPLACE FUNCTION public.purchase_reward(p_buyer_id uuid, p_reward_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
	v_reward RECORD;
	v_price INTEGER;
	v_new_balance INTEGER;
	v_idx INTEGER;
	v_item JSONB;
	v_used INTEGER;
	v_stock INTEGER;
	v_type TEXT;
	v_data JSONB;
	v_updated JSONB;
	v_tx_id UUID;
	v_delivery_hint TEXT;
BEGIN
	-- Lock reward row for update to avoid race on stock
	SELECT * INTO v_reward FROM rewards WHERE id = p_reward_id FOR UPDATE;
	IF NOT FOUND THEN
		RETURN json_build_object('success', false, 'error', 'Reward not found');
	END IF;
	IF v_reward.is_active IS NOT TRUE THEN
		RETURN json_build_object('success', false, 'error', 'Reward is inactive');
	END IF;

	v_price := v_reward.price;

	-- Check buyer balance and deduct
	UPDATE stars
	SET stardust = stardust - v_price
	WHERE id = p_buyer_id AND stardust >= v_price
	RETURNING stardust INTO v_new_balance;
	IF NOT FOUND THEN
		RETURN json_build_object('success', false, 'error', 'Insufficient stardust');
	END IF;

	-- Find first available delivery_data item (used < stock)
	SELECT j.ordinality - 1 AS idx, j.elem AS item
	INTO v_idx, v_item
	FROM jsonb_array_elements(v_reward.delivery_data) WITH ORDINALITY AS j(elem, ordinality)
	WHERE COALESCE((j.elem->>'used')::int, 0) < COALESCE((j.elem->>'stock')::int, 0)
	ORDER BY j.ordinality
	LIMIT 1;

	IF v_item IS NULL THEN
		-- Refund if nothing available
		UPDATE stars SET stardust = stardust + v_price WHERE id = p_buyer_id;
		RETURN json_build_object('success', false, 'error', 'Out of stock');
	END IF;

	v_used := COALESCE((v_item->>'used')::int, 0) + 1;
	v_stock := COALESCE((v_item->>'stock')::int, 0);

	-- Determine type and data to return
	IF (v_item ? 'code') THEN
		v_type := 'code';
		v_data := jsonb_build_object('code', v_item->>'code');
	ELSIF (v_item ? 'link') THEN
		v_type := 'link';
		v_data := jsonb_build_object('link', v_item->>'link');
	ELSIF (v_item ? 'fetch') THEN
		v_type := 'fetch';
		v_data := jsonb_build_object('fetch', v_item->'fetch');
	ELSE
		-- Unknown entry; refund and abort
		UPDATE stars SET stardust = stardust + v_price WHERE id = p_buyer_id;
		RETURN json_build_object('success', false, 'error', 'Invalid reward entry');
	END IF;

	-- Update used count in the array element
	v_item := v_item || jsonb_build_object('used', v_used);
	v_updated := jsonb_set(v_reward.delivery_data, ARRAY[v_idx::text], v_item, false);

	UPDATE rewards SET delivery_data = v_updated, updated_at = NOW() WHERE id = v_reward.id;

	-- Record transaction
	INSERT INTO stardust_transactions (star_id, transaction_type, amount, description, reference_id, meta)
	VALUES (
		p_buyer_id,
		'reward_purchase',
		-v_price,
		'Purchased reward ' || v_reward.title,
		v_reward.id,
		jsonb_build_object('type', v_type, 'data', v_data, 'index', v_idx)
	)
	RETURNING id INTO v_tx_id;

	-- Build delivery hint for notification
	IF v_type = 'code' THEN
		v_delivery_hint := ' Code: ' || COALESCE(v_data->>'code', '');
	ELSIF v_type = 'link' THEN
		v_delivery_hint := ' Link: ' || COALESCE(v_data->>'link', '');
	ELSIF v_type = 'fetch' THEN
		v_delivery_hint := ' Fetch: ' || COALESCE((v_data->'fetch'->>'url'), 'see receipt');
	ELSE
		v_delivery_hint := '';
	END IF;

	-- Notify buyer about the purchase including delivery details
	INSERT INTO star_notifications (star_id, type, title, message, reference_id)
	VALUES (
		p_buyer_id,
		'reward_purchased',
		'Reward purchased',
		'You purchased: ' || v_reward.title || ' for ' || v_price::text || ' Stardust.' || v_delivery_hint,
		v_reward.id
	);

	RETURN json_build_object('success', true, 'type', v_type, 'data', v_data, 'receipt_id', v_tx_id);

EXCEPTION WHEN OTHERS THEN
	RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.subvector(vector, integer, integer)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$subvector$function$


CREATE OR REPLACE FUNCTION public.l1_distance(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$l1_distance$function$


CREATE OR REPLACE FUNCTION public.vector_dims(vector)
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_dims$function$


CREATE OR REPLACE FUNCTION public.vector_norm(vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_norm$function$


CREATE OR REPLACE FUNCTION public.l2_normalize(vector)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$l2_normalize$function$


CREATE OR REPLACE FUNCTION public.binary_quantize(vector)
 RETURNS bit
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$binary_quantize$function$


CREATE OR REPLACE FUNCTION public.vector_add(vector, vector)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_add$function$


CREATE OR REPLACE FUNCTION public.vector_sub(vector, vector)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_sub$function$


CREATE OR REPLACE FUNCTION public.vector_mul(vector, vector)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_mul$function$


CREATE OR REPLACE FUNCTION public.vector_concat(vector, vector)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_concat$function$


CREATE OR REPLACE FUNCTION public.debug_star_follows_comprehensive(p_star_id uuid DEFAULT NULL::uuid, p_starname text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_star RECORD;
  v_debug_info JSON;
BEGIN
  -- Find the star by id or starname
  IF p_star_id IS NOT NULL THEN
    SELECT * INTO v_star FROM stars WHERE id = p_star_id LIMIT 1;
  ELSIF p_starname IS NOT NULL THEN
    SELECT * INTO v_star FROM stars WHERE star_name = p_starname LIMIT 1;
  ELSE
    RETURN json_build_object('success', false, 'error', 'No star_id or starname provided');
  END IF;
  
  IF v_star IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;

  -- Debug info about follows
  SELECT json_build_object(
    'star_found', json_build_object(
      'id', v_star.id,
      'star_name', v_star.star_name,
      'display_name', v_star.display_name
    ),
    'total_follows_in_table', (
      SELECT COUNT(*) FROM star_follows
    ),
    'follows_where_this_star_is_follower', (
      SELECT COUNT(*) FROM star_follows WHERE follower_id = v_star.id
    ),
    'follows_where_this_star_is_following', (
      SELECT COUNT(*) FROM star_follows WHERE following_id = v_star.id
    ),
    'all_follows_for_this_star_as_follower', (
      SELECT json_agg(
        json_build_object(
          'id', sf.id,
          'follower_id', sf.follower_id,
          'following_id', sf.following_id,
          'created_at', sf.created_at
        )
      ) FROM star_follows sf WHERE sf.follower_id = v_star.id
    ),
    'all_follows_for_this_star_as_following', (
      SELECT json_agg(
        json_build_object(
          'id', sf.id,
          'follower_id', sf.follower_id,
          'following_id', sf.following_id,
          'created_at', sf.created_at
        )
      ) FROM star_follows sf WHERE sf.following_id = v_star.id
    ),
    'sample_all_follows', (
      SELECT json_agg(sf) FROM (SELECT * FROM star_follows LIMIT 10) sf
    )
  ) INTO v_debug_info;

  RETURN json_build_object(
    'success', true,
    'debug', v_debug_info
  );
END;
$function$


CREATE OR REPLACE FUNCTION public.create_first_byte_instance()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  -- Create the first instance only for truly recurring bytes (not 'once' or 'never')
  IF NEW.recurrence_type NOT IN ('once', 'never') THEN
    INSERT INTO byte_instances(
      id, byte_id, instance_number, start_time, end_time, is_active, participants_count, completions_count
    ) VALUES (
      uuid_generate_v4(), 
      NEW.id, 
      1, 
      COALESCE(NEW.created_at, NOW()),
      COALESCE(NEW.created_at, NOW()) + make_interval(days => COALESCE(NEW.duration_days, 7)),
      true, 
      0, 
      0
    );
  END IF;
  
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION public.vector_recv(internal, oid, integer)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_recv$function$


CREATE OR REPLACE FUNCTION public.vector_in(cstring, oid, integer)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_in$function$


CREATE OR REPLACE FUNCTION public.vector_out(vector)
 RETURNS cstring
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_out$function$


CREATE OR REPLACE FUNCTION public.vector_typmod_in(cstring[])
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_typmod_in$function$


CREATE OR REPLACE FUNCTION public.vector_send(vector)
 RETURNS bytea
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_send$function$


CREATE OR REPLACE FUNCTION public.l2_distance(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$l2_distance$function$


CREATE OR REPLACE FUNCTION public.inner_product(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$inner_product$function$


CREATE OR REPLACE FUNCTION public.cosine_distance(vector, vector)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$cosine_distance$function$


CREATE OR REPLACE FUNCTION public.halfvec_le(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_le$function$


CREATE OR REPLACE FUNCTION public.halfvec_eq(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_eq$function$


CREATE OR REPLACE FUNCTION public.halfvec_ne(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_ne$function$


CREATE OR REPLACE FUNCTION public.halfvec_ge(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_ge$function$


CREATE OR REPLACE FUNCTION public.halfvec_gt(halfvec, halfvec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_gt$function$


CREATE OR REPLACE FUNCTION public.halfvec_cmp(halfvec, halfvec)
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_cmp$function$


CREATE OR REPLACE FUNCTION public.halfvec_l2_squared_distance(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_l2_squared_distance$function$


CREATE OR REPLACE FUNCTION public.halfvec_negative_inner_product(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_negative_inner_product$function$


CREATE OR REPLACE FUNCTION public.halfvec_spherical_distance(halfvec, halfvec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_spherical_distance$function$


CREATE OR REPLACE FUNCTION public.halfvec_accum(double precision[], halfvec)
 RETURNS double precision[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_accum$function$


CREATE OR REPLACE FUNCTION public.halfvec_avg(double precision[])
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_avg$function$


CREATE OR REPLACE FUNCTION public.halfvec_combine(double precision[], double precision[])
 RETURNS double precision[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_combine$function$


CREATE OR REPLACE FUNCTION public.halfvec(halfvec, integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec$function$


CREATE OR REPLACE FUNCTION public.halfvec_to_vector(halfvec, integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_to_vector$function$


CREATE OR REPLACE FUNCTION public.vector_to_halfvec(vector, integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.array_to_halfvec(integer[], integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.array_to_halfvec(real[], integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.array_to_halfvec(double precision[], integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.array_to_halfvec(numeric[], integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.halfvec_to_float4(halfvec, integer, boolean)
 RETURNS real[]
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_to_float4$function$


CREATE OR REPLACE FUNCTION public.hamming_distance(bit, bit)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$hamming_distance$function$


CREATE OR REPLACE FUNCTION public.jaccard_distance(bit, bit)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$jaccard_distance$function$


CREATE OR REPLACE FUNCTION public.sparsevec_in(cstring, oid, integer)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_in$function$


CREATE OR REPLACE FUNCTION public.sparsevec_out(sparsevec)
 RETURNS cstring
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_out$function$


CREATE OR REPLACE FUNCTION public.sparsevec_typmod_in(cstring[])
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_typmod_in$function$


CREATE OR REPLACE FUNCTION public.sparsevec_recv(internal, oid, integer)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_recv$function$


CREATE OR REPLACE FUNCTION public.sparsevec_send(sparsevec)
 RETURNS bytea
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_send$function$


CREATE OR REPLACE FUNCTION public.l2_distance(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_l2_distance$function$


CREATE OR REPLACE FUNCTION public.inner_product(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_inner_product$function$


CREATE OR REPLACE FUNCTION public.cosine_distance(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_cosine_distance$function$


CREATE OR REPLACE FUNCTION public.l1_distance(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_l1_distance$function$


CREATE OR REPLACE FUNCTION public.l2_norm(sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_l2_norm$function$


CREATE OR REPLACE FUNCTION public.l2_normalize(sparsevec)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_l2_normalize$function$


CREATE OR REPLACE FUNCTION public.sparsevec_lt(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_lt$function$


CREATE OR REPLACE FUNCTION public.sparsevec_le(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_le$function$


CREATE OR REPLACE FUNCTION public.sparsevec_eq(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_eq$function$


CREATE OR REPLACE FUNCTION public.sparsevec_ne(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_ne$function$


CREATE OR REPLACE FUNCTION public.sparsevec_ge(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_ge$function$


CREATE OR REPLACE FUNCTION public.sparsevec_gt(sparsevec, sparsevec)
 RETURNS boolean
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_gt$function$


CREATE OR REPLACE FUNCTION public.sparsevec_cmp(sparsevec, sparsevec)
 RETURNS integer
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_cmp$function$


CREATE OR REPLACE FUNCTION public.sparsevec_l2_squared_distance(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_l2_squared_distance$function$


CREATE OR REPLACE FUNCTION public.sparsevec_negative_inner_product(sparsevec, sparsevec)
 RETURNS double precision
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_negative_inner_product$function$


CREATE OR REPLACE FUNCTION public.sparsevec(sparsevec, integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec$function$


CREATE OR REPLACE FUNCTION public.vector_to_sparsevec(vector, integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$vector_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.sparsevec_to_vector(sparsevec, integer, boolean)
 RETURNS vector
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_to_vector$function$


CREATE OR REPLACE FUNCTION public.halfvec_to_sparsevec(halfvec, integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$halfvec_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.sparsevec_to_halfvec(sparsevec, integer, boolean)
 RETURNS halfvec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$sparsevec_to_halfvec$function$


CREATE OR REPLACE FUNCTION public.array_to_sparsevec(integer[], integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.array_to_sparsevec(real[], integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.array_to_sparsevec(double precision[], integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.array_to_sparsevec(numeric[], integer, boolean)
 RETURNS sparsevec
 LANGUAGE c
 IMMUTABLE PARALLEL SAFE STRICT
AS '$libdir/vector', $function$array_to_sparsevec$function$


CREATE OR REPLACE FUNCTION public.get_leaderboard(p_metric text DEFAULT 'total_bytes'::text, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
	v_items JSON;
	v_total INT;
	v_has_more BOOLEAN;
BEGIN
	-- Total count for has_more
	SELECT COUNT(*) INTO v_total FROM stars;

	WITH ordered AS (
		SELECT
			ROW_NUMBER() OVER (
				ORDER BY
					current_streak DESC NULLS LAST,
					longest_streak DESC NULLS LAST,
					total_bytes_completed DESC NULLS LAST,
					created_at ASC
			) AS rank,
			id,
			star_name,
			display_name,
			avatar,
			is_premium,
			stardust,
			level,
			total_bytes_completed,
			current_streak,
			longest_streak
		FROM stars
	), paged AS (
		SELECT *
		FROM ordered
		WHERE rank > p_offset AND rank <= p_offset + p_limit
		ORDER BY rank
	)
	SELECT COALESCE(json_agg(json_build_object(
		'rank', rank,
		'id', id,
		'starname', star_name,
		'display_name', display_name,
		'avatar', avatar,
		'is_premium', is_premium,
		'stardust', stardust,
		'level', level,
		'totalbytescompleted', total_bytes_completed,
		'current_streak', current_streak,
		'longest_streak', longest_streak
	)), '[]')
	INTO v_items
	FROM paged;

	v_has_more := (p_offset + p_limit) < v_total;

	RETURN json_build_object(
		'success', true,
		'items', v_items,
		'has_more', v_has_more,
		'next_offset', p_offset + p_limit,
		'total', v_total
	);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_star_by_id(p_star_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_star RECORD;
BEGIN
  SELECT * INTO v_star FROM stars WHERE id = p_star_id;
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  RETURN json_build_object(
    'success', true,
    'star', row_to_json(v_star)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.check_username_unique(p_username text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_taken_active BOOLEAN;
BEGIN
  IF p_username IS NULL OR length(trim(p_username)) = 0 THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid username'
    );
  END IF;

  -- "Active" claim means: verified account, or unverified but within 15 minutes window
  SELECT EXISTS (
    SELECT 1
    FROM stars
    WHERE lower(star_name) = lower(trim(p_username))
      AND (
        is_verified = true
        OR email_verified = true
        OR (
          is_verified = false
          AND email_verified = false
          AND NOW() <= COALESCE(updated_at, created_at) + INTERVAL '15 minutes'
        )
      )
  ) INTO v_taken_active;

  IF v_taken_active THEN
    RETURN json_build_object('success', false, 'message', 'Username is already taken');
  END IF;

  RETURN json_build_object('success', true, 'message', 'Username is unique');
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.distribute_stardust_on_instance_close()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_base INTEGER;
  v_diff byte_difficulty;
  v_type byte_type;
  v_reward INTEGER;
  v_title TEXT;
BEGIN
  -- Only when instance transitions to inactive
  IF TG_OP = 'UPDATE' AND NEW.is_active = false AND OLD.is_active = true THEN
    -- Pull base data from the byte
    SELECT b.stardust_reward, b.difficulty, b.type, b.title
    INTO v_base, v_diff, v_type, v_title
    FROM bytes b
    WHERE b.id = NEW.byte_id;

    v_reward := compute_instance_stardust(v_base, v_diff, v_type, COALESCE(NEW.participants_count, 0));

    -- Award to all participants marked completed for this instance
    INSERT INTO stardust_transactions(id, star_id, transaction_type, amount, description, reference_id, meta)
    SELECT uuid_generate_v4(), bp.star_id, 'byte_completion', v_reward,
      'Completed byte', NEW.byte_id,
      jsonb_build_object('byte_instance_id', NEW.id, 'instance_number', NEW.instance_number)
    FROM byte_participants bp
    WHERE bp.byte_id = NEW.byte_id AND bp.byte_instance_id = NEW.id AND bp.status = 'completed';

    -- Notify participants of credited Stardust
    INSERT INTO star_notifications (star_id, type, title, message, reference_id)
    SELECT bp.star_id,
           'stardust_credited',
           'Stardust credited',
           'You earned ' || v_reward::text || ' Stardust for completing "' || COALESCE(v_title, 'a byte') || '" (instance #' || NEW.instance_number::text || ').',
           NEW.byte_id
    FROM byte_participants bp
    WHERE bp.byte_id = NEW.byte_id AND bp.byte_instance_id = NEW.id AND bp.status = 'completed';
  END IF;
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION public.get_reward_by_id(p_reward_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
	v_reward RECORD;
	v_stock_total INTEGER := 0;
	v_used_total  INTEGER := 0;
BEGIN
	SELECT r.* INTO v_reward FROM rewards r WHERE r.id = p_reward_id;
	IF NOT FOUND THEN
		RETURN json_build_object('success', false, 'error', 'Reward not found');
	END IF;

	SELECT
		COALESCE(SUM((elem->>'stock')::int), 0) AS stock_total,
		COALESCE(SUM(COALESCE((elem->>'used')::int, 0)), 0) AS used_total
	INTO v_stock_total, v_used_total
	FROM jsonb_array_elements(v_reward.delivery_data) AS t(elem);

	RETURN json_build_object(
		'success', true,
		'reward', json_build_object(
			'id', v_reward.id,
			'lister_id', v_reward.lister_id,
			'title', v_reward.title,
			'description', v_reward.description,
			'price', v_reward.price,
			'type', v_reward.type,
			'image_url', COALESCE(v_reward.image_url, ARRAY[]::text[]),
			'is_active', v_reward.is_active,
			'usage_type', v_reward.usage_type,
			'delivery_type', v_reward.delivery_type,
			'delivery_instructions', v_reward.delivery_instructions,
			'stock_total', v_stock_total,
			'used_total', v_used_total
		)
	);

EXCEPTION WHEN OTHERS THEN
	RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_user_account(p_email text, p_password text, p_star_name text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user_id UUID;
  v_verification_code TEXT;
  v_password_hash TEXT;
  v_result JSON;
BEGIN
  -- Check if verified user with this email exists
  IF EXISTS (
    SELECT 1 FROM stars 
    WHERE email = p_email 
    AND email_verified = true
  ) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User with this email already exists'
    );
  END IF;

  -- Check if unverified user with this email exists (still pending verification)
  IF EXISTS (
    SELECT 1 FROM stars 
    WHERE email = p_email 
    AND email_verified = false
  ) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User with this email already exists'
    );
  END IF;

  -- Check if a verified user with this username exists (permanent)
  IF EXISTS (
    SELECT 1 FROM stars 
    WHERE lower(star_name) = lower(p_star_name)
      AND (is_verified = true OR email_verified = true)
  ) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Username is already taken'
    );
  END IF;

  -- Check if an unverified, not-expired reservation exists for this username
  IF EXISTS (
    SELECT 1 FROM stars 
    WHERE lower(star_name) = lower(p_star_name)
      AND is_verified = false
      AND email_verified = false
      AND NOW() <= COALESCE(updated_at, created_at) + INTERVAL '15 minutes'
  ) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Username is already taken'
    );
  END IF;

  -- Optional cleanup: remove lingering unverified accounts with same email or username that have no token
  DELETE FROM stars 
  WHERE (email = p_email OR lower(star_name) = lower(p_star_name))
  AND email_verified = false 
  AND email_verification_token IS NULL;

  -- Release expired unverified username reservations (> 15 minutes)
  DELETE FROM stars
  WHERE lower(star_name) = lower(p_star_name)
    AND is_verified = false
    AND email_verified = false
    AND NOW() > COALESCE(updated_at, created_at) + INTERVAL '15 minutes';

  -- Generate 6-character alphanumeric verification code (A-Z, 0-9)
  v_verification_code := (
    SELECT string_agg(
      substr('ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789', (floor(random()*36)::int + 1), 1),
      ''
    )
    FROM generate_series(1,6)
  );

  -- Hash password using pgcrypto
  v_password_hash := crypt(p_password, gen_salt('bf', 12));

  -- Insert new user
  INSERT INTO stars (
    email,
    password_hash,
    star_name,
    email_verified,
    email_verification_token,
    avatar,
    bio,
    stardust,
    level,
    is_verified
  ) VALUES (
    p_email,
    v_password_hash,
    p_star_name,
    false,
    v_verification_code,
    '/placeholder-star.jpg',
    NULL,
  0,
  0,
    false
  ) RETURNING id INTO v_user_id;

  -- Return success with user data (standard shape)
  SELECT json_build_object(
    'success', true,
    'user', json_build_object(
      'id', id,
      'email', email,
      'star_name', star_name,
      'avatar', avatar,
      'bio', bio,
      'stardust', stardust,
      'level', level,
      'display_name', display_name,
      'total_bytes_completed', total_bytes_completed,
      'current_streak', current_streak,
      'longest_streak', longest_streak,
      'is_premium', is_premium
    ),
    'verification_code', v_verification_code,
    'message', 'User created successfully. Please verify your email.'
  ) INTO v_result
  FROM stars WHERE id = v_user_id;

  RETURN v_result;

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.get_star_public_profile(p_star_id uuid DEFAULT NULL::uuid, p_starname text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
	v_star RECORD;
	v_bytes JSON;
	v_collections JSON;
	v_proofs JSON;
	v_regrets JSON;
	v_notes JSON;
	v_rewards JSON;
	v_followers JSON;
	v_following JSON;
	v_participations JSON;
	v_followers_count INT;
	v_following_count INT;
BEGIN
	-- Find the star by id or starname
	SELECT * INTO v_star FROM stars WHERE (id = p_star_id OR star_name = p_starname) LIMIT 1;
	IF v_star IS NULL THEN
		RETURN json_build_object('success', false, 'error', 'Star not found');
	END IF;

	-- Bytes (challenges) created by the star
	SELECT coalesce(json_agg(b), '[]') INTO v_bytes FROM bytes b WHERE b.creator_id = v_star.id;

	-- Byte collections owned by the star
	SELECT coalesce(json_agg(c), '[]') INTO v_collections FROM byte_collections c WHERE c.star_id = v_star.id;

	-- Byte proofs submitted by the star
	SELECT coalesce(json_agg(p), '[]') INTO v_proofs 
	FROM byte_proofs p 
	JOIN byte_participants bp ON p.participant_id = bp.id 
	WHERE bp.star_id = v_star.id;

	-- Regrets by the star
	SELECT coalesce(json_agg(r), '[]') INTO v_regrets FROM regrets r WHERE r.star_id = v_star.id;

	-- Progress notes by the star
	SELECT coalesce(json_agg(n), '[]') INTO v_notes FROM progress_notes n WHERE n.star_id = v_star.id;

	-- Rewards listed by the star
	SELECT coalesce(json_agg(rw), '[]') INTO v_rewards FROM rewards rw WHERE rw.lister_id = v_star.id;

	-- Followers (stars who follow this star) - include star details
	SELECT coalesce(json_agg(
		json_build_object(
			'id', sf.id,
			'follower_id', sf.follower_id,
			'following_id', sf.following_id,
			'created_at', sf.created_at,
			'follower_star', json_build_object(
				'id', fs.id,
				'starname', fs.star_name,
				'display_name', fs.display_name,
				'avatar', fs.avatar,
				'is_premium', fs.is_premium
			)
		)
	), '[]') INTO v_followers 
	FROM star_follows sf
	LEFT JOIN stars fs ON fs.id = sf.follower_id
	WHERE sf.following_id = v_star.id;
	
	SELECT COUNT(DISTINCT f.follower_id) INTO v_followers_count FROM star_follows f WHERE f.following_id = v_star.id;

	-- Following (stars this star follows) - include star details
	SELECT coalesce(json_agg(
		json_build_object(
			'id', sf.id,
			'follower_id', sf.follower_id,
			'following_id', sf.following_id,
			'created_at', sf.created_at,
			'following_star', json_build_object(
				'id', fs.id,
				'starname', fs.star_name,
				'display_name', fs.display_name,
				'avatar', fs.avatar,
				'is_premium', fs.is_premium
			)
		)
	), '[]') INTO v_following 
	FROM star_follows sf
	LEFT JOIN stars fs ON fs.id = sf.following_id
	WHERE sf.follower_id = v_star.id;
	
	SELECT COUNT(DISTINCT f.following_id) INTO v_following_count FROM star_follows f WHERE f.follower_id = v_star.id;

	-- Byte participations (bytes this star has joined)
	SELECT coalesce(json_agg(bp), '[]') INTO v_participations FROM byte_participants bp WHERE bp.star_id = v_star.id;

	RETURN json_build_object(
		'success', true,
		'star', json_build_object(
			'id', v_star.id,
			'starname', v_star.star_name,
			'display_name', v_star.display_name,
			'bio', v_star.bio,
			'avatar', v_star.avatar,
			'is_premium', v_star.is_premium,
			'stardust', v_star.stardust,
			'level', v_star.level,
			'totalbytescompleted', v_star.total_bytes_completed,
			'current_streak', v_star.current_streak,
			'longest_streak', v_star.longest_streak
			,'followers_count', v_followers_count
			,'following_count', v_following_count
		),
		'bytes', v_bytes,
		'collections', v_collections,
		'proofs', v_proofs,
		'regrets', v_regrets,
		'notes', v_notes,
		'rewards', v_rewards,
		'followers', v_followers,
		'following', v_following,
		'participations', v_participations
	);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_homepage_bytes(p_type_filter text DEFAULT 'all'::text, p_section_limit integer DEFAULT 10, p_latest_limit integer DEFAULT 24, p_rewards_limit integer DEFAULT 12)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_type byte_type;
  v_collections JSON := '[]'::json;
  v_featured JSON := '[]'::json;
  v_hot JSON := '[]'::json;
  v_highest JSON := '[]'::json;
  v_latest JSON := '[]'::json;
  v_rewards JSON := '[]'::json;
BEGIN
  -- Normalize filter
  IF lower(p_type_filter) IN ('physical','digital') THEN
    v_type := lower(p_type_filter)::byte_type;
  ELSE
    v_type := NULL;
  END IF;

  -- Top collections by total participants across active bytes
  WITH agg AS (
    SELECT b.collection_id,
           SUM(COALESCE(b.current_participants, 0)) AS total_participants,
           COUNT(*) AS bytes_count
    FROM bytes b
    WHERE b.is_active IS TRUE
      AND b.collection_id IS NOT NULL
      AND (v_type IS NULL OR b.type = v_type)
    GROUP BY b.collection_id
  ), topc AS (
    SELECT a.*, c.title, c.image_url
    FROM agg a
    JOIN byte_collections c ON c.id = a.collection_id
    WHERE c.is_public IS TRUE
    ORDER BY a.total_participants DESC NULLS LAST
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(json_build_object(
      'id', collection_id,
      'title', title,
      'image_url', image_url,
      'total_participants', total_participants,
      'bytes_count', bytes_count
  )), '[]'::json)
  INTO v_collections
  FROM topc;

  -- Featured bytes
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE AND b.is_featured IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_featured FROM q;

  -- Hot bytes (most participants)
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.current_participants DESC NULLS LAST, b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_hot FROM q;

  -- Highest rewards
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.stardust_reward DESC NULLS LAST, b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_highest FROM q;

  -- Latest
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.created_at DESC
    LIMIT p_latest_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_latest FROM q;

  -- Rewards banner/items (reuse existing helper function)
  SELECT COALESCE((get_rewards(p_rewards_limit, 0, true) -> 'items'), '[]'::json)
  INTO v_rewards;

  RETURN json_build_object(
    'success', true,
    'collections', v_collections,
    'featured', v_featured,
    'hot', v_hot,
    'highest', v_highest,
    'latest', v_latest,
    'rewards', v_rewards
  );
EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_byte_details(p_byte_id uuid, p_requesting_star_id uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_byte RECORD;
  v_creator RECORD;
  v_comments JSON;
  v_proofs JSON;
  v_progress_notes JSON;
  v_regrets JSON;
  v_user_participation RECORD;
  v_has_user_participation BOOLEAN := FALSE;
  v_user_participation_json JSON := NULL;
  v_participants_count INTEGER;
  v_completions_count INTEGER;
BEGIN
  -- Get current participants count
  SELECT COUNT(*) INTO v_participants_count
  FROM byte_participants
  WHERE byte_id = p_byte_id AND status = 'active';
  
  -- Get completions count
  SELECT COUNT(*) INTO v_completions_count
  FROM byte_participants
  WHERE byte_id = p_byte_id AND status = 'completed';

  -- Get byte details with creator info
  SELECT 
    b.*,
    s.star_name as creator_star_name,
    s.display_name as creator_display_name,
    s.avatar as creator_avatar,
    s.is_verified as creator_is_verified,
    s.level as creator_level,
    s.is_premium as creator_is_premium
  INTO v_byte
  FROM bytes b
  JOIN stars s ON b.creator_id = s.id
  WHERE b.id = p_byte_id AND b.is_active = true;
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found');
  END IF;
  
  -- Get user participation status if requesting star provided
  IF p_requesting_star_id IS NOT NULL THEN
    SELECT * INTO v_user_participation
    FROM byte_participants
    WHERE byte_id = p_byte_id AND star_id = p_requesting_star_id;
    IF FOUND THEN
      v_has_user_participation := TRUE;
      v_user_participation_json := json_build_object(
        'id', v_user_participation.id,
        'status', v_user_participation.status,
        'joined_at', v_user_participation.joined_at,
        'completed_at', v_user_participation.completed_at,
        'current_proof_count', v_user_participation.current_proof_count,
        'required_proof_count', v_user_participation.required_proof_count,
        'stardust_earned', v_user_participation.stardust_earned
      );
    END IF;
  END IF;
  
  -- Get comments with author info
  SELECT json_agg(
    json_build_object(
      'id', c.id,
      'content', c.content,
      'created_at', c.created_at,
      'author', json_build_object(
        'star_name', s.star_name,
        'display_name', s.display_name,
        'avatar', s.avatar,
        'is_verified', s.is_verified,
        'level', s.level,
        'is_premium', s.is_premium
      )
    ) ORDER BY c.created_at DESC
  ) INTO v_comments
  FROM comments c
  JOIN stars s ON c.star_id = s.id
  WHERE c.byte_id = p_byte_id;
  
  -- Get byte proofs with participant info
  SELECT json_agg(
    json_build_object(
      'id', bp.id,
      'proof_number', bp.proof_number,
      'proof_text', bp.proof_text,
      'proof_image_url', bp.proof_image_url,
      'submitted_at', bp.submitted_at,
      'is_approved', bp.is_approved,
      'approved_at', bp.approved_at,
      'participant', json_build_object(
        'star_name', s.star_name,
        'display_name', s.display_name,
        'avatar', s.avatar,
        'is_verified', s.is_verified,
        'level', s.level,
        'is_premium', s.is_premium
      )
    ) ORDER BY bp.submitted_at DESC
  ) INTO v_proofs
  FROM byte_proofs bp
  JOIN byte_participants bpart ON bp.participant_id = bpart.id
  JOIN stars s ON bpart.star_id = s.id
  WHERE bpart.byte_id = p_byte_id;
  
  -- Get progress notes related to this byte
  SELECT json_agg(
    json_build_object(
      'id', pn.id,
      'title', pn.title,
      'content', pn.content,
      'image_url', pn.image_url,
      'is_question', pn.is_question,
      'created_at', pn.created_at,
      'author', json_build_object(
        'star_name', s.star_name,
        'display_name', s.display_name,
        'avatar', s.avatar,
        'is_verified', s.is_verified,
        'level', s.level,
        'is_premium', s.is_premium
      )
    ) ORDER BY pn.created_at DESC
  ) INTO v_progress_notes
  FROM progress_notes pn
  JOIN stars s ON pn.star_id = s.id
  WHERE pn.byte_id = p_byte_id;
  
  -- Get regrets related to this byte
  SELECT json_agg(
    json_build_object(
      'id', r.id,
      'title', r.title,
      'content', r.content,
      'created_at', r.created_at,
      'author', json_build_object(
        'star_name', s.star_name,
        'display_name', s.display_name,
        'avatar', s.avatar,
        'is_verified', s.is_verified,
        'level', s.level,
        'is_premium', s.is_premium
      )
    ) ORDER BY r.created_at DESC
  ) INTO v_regrets
  FROM regrets r
  JOIN stars s ON r.star_id = s.id
  WHERE r.byte_id = p_byte_id;
  
  RETURN json_build_object(
    'success', true,
    'byte', json_build_object(
      'id', v_byte.id,
      'title', v_byte.title,
      'description', v_byte.description,
      'type', v_byte.type,
      'category', v_byte.category,
      'difficulty', v_byte.difficulty,
      'stardust_reward', v_byte.stardust_reward,
      'estimated_duration_minutes', v_byte.estimated_duration_minutes,
      'max_participants', v_byte.max_participants,
      'current_participants', v_participants_count,
      'requires_proof', v_byte.requires_proof,
      'auto_approve', v_byte.auto_approve,
      'proof_instructions', v_byte.proof_instructions,
      'required_proofs_count', v_byte.required_proofs_count,
      'tags', v_byte.tags,
      'duration_days', v_byte.duration_days,
      'expires_at', v_byte.expires_at,
      'preview_image_url', v_byte.preview_image_url,
      'created_at', v_byte.created_at,
      'recurrence_type', v_byte.recurrence_type,
      'custom_recurrence_days', v_byte.custom_recurrence_days,
      'completions_count', v_completions_count,
      'is_active', v_byte.is_active,
      'challenge_type', v_byte.type,
      'creator', json_build_object(
        'star_name', v_byte.creator_star_name,
        'display_name', v_byte.creator_display_name,
        'avatar', v_byte.creator_avatar,
        'is_verified', v_byte.creator_is_verified,
        'level', v_byte.creator_level,
        'is_premium', v_byte.creator_is_premium
      ),
  'user_participation', v_user_participation_json
    ),
    'comments', COALESCE(v_comments, '[]'::json),
    'proofs', COALESCE(v_proofs, '[]'::json),
    'progress_notes', COALESCE(v_progress_notes, '[]'::json),
    'regrets', COALESCE(v_regrets, '[]'::json)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_active_bytes(p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_bytes JSON;
BEGIN
  SELECT json_agg(
    json_build_object(
      'id', by.id,
      'title', by.title,
      'description', by.description,
      'type', by.type,
      'category', by.category,
      'difficulty', by.difficulty,
      'stardust_reward', by.stardust_reward,
      'current_participants', by.current_participants,
      'max_participants', by.max_participants,
      'creator_name', s.star_name,
      'created_at', by.created_at
    )
  ) INTO v_bytes
  FROM bytes by
  JOIN stars s ON by.creator_id = s.id
  WHERE by.is_active = true
  ORDER BY by.created_at DESC
  LIMIT p_limit OFFSET p_offset;
  
  RETURN json_build_object(
    'success', true,
    'bytes', COALESCE(v_bytes, '[]'::json)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.add_byte_comment(p_byte_id uuid, p_star_id uuid, p_content text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_comment_id UUID;
BEGIN
  -- Validate inputs
  IF p_content IS NULL OR trim(p_content) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Comment content cannot be empty');
  END IF;
  
  -- Check if byte exists and is active
  IF NOT EXISTS (SELECT 1 FROM bytes WHERE id = p_byte_id AND is_active = true) THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found or inactive');
  END IF;
  
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  -- Insert comment
  INSERT INTO comments (star_id, byte_id, content)
  VALUES (p_star_id, p_byte_id, trim(p_content))
  RETURNING id INTO v_comment_id;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Comment added successfully',
    'comment_id', v_comment_id
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.change_password(p_user_id uuid, p_current_password text, p_new_password text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_password_hash TEXT;
BEGIN
  -- Find user
  SELECT * INTO v_user
  FROM stars
  WHERE id = p_user_id;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not found'
    );
  END IF;

  -- Verify current password
  IF NOT (v_user.password_hash = crypt(p_current_password, v_user.password_hash)) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Current password is incorrect'
    );
  END IF;

  -- Hash new password
  v_password_hash := crypt(p_new_password, gen_salt('bf', 12));

  -- Update password
  UPDATE stars
  SET 
    password_hash = v_password_hash,
    updated_at = NOW()
  WHERE id = p_user_id;

  RETURN json_build_object(
    'success', true,
    'message', 'Password changed successfully'
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.follow_star(p_follower_id uuid, p_following_id uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
	v_exists BOOLEAN;
BEGIN
	IF p_follower_id IS NULL OR p_following_id IS NULL THEN
		RETURN json_build_object('success', false, 'error', 'Invalid ids');
	END IF;
	IF p_follower_id = p_following_id THEN
		RETURN json_build_object('success', false, 'error', 'Cannot follow yourself');
	END IF;
	
	-- Check if already following
	SELECT EXISTS (
		SELECT 1 FROM star_follows f
		WHERE f.follower_id = p_follower_id AND f.following_id = p_following_id
	) INTO v_exists;
	
	IF v_exists THEN
		-- Unfollow: remove the relationship
		DELETE FROM star_follows 
		WHERE follower_id = p_follower_id AND following_id = p_following_id;
		RETURN json_build_object('success', true, 'action', 'unfollowed', 'message', 'Unfollowed successfully');
	ELSE
		-- Follow: create the relationship
		INSERT INTO star_follows (follower_id, following_id)
		VALUES (p_follower_id, p_following_id);
		RETURN json_build_object('success', true, 'action', 'followed', 'message', 'Followed successfully');
	END IF;
END;
$function$


CREATE OR REPLACE FUNCTION public.get_homepage_bytes(p_type_filter text DEFAULT 'all'::text, p_section_limit integer DEFAULT 10, p_latest_limit integer DEFAULT 24)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_type byte_type;
  v_collections JSON := '[]'::json;
  v_featured JSON := '[]'::json;
  v_hot JSON := '[]'::json;
  v_highest JSON := '[]'::json;
  v_latest JSON := '[]'::json;
BEGIN
  -- Normalize filter
  IF lower(p_type_filter) IN ('physical','digital') THEN
    v_type := lower(p_type_filter)::byte_type;
  ELSE
    v_type := NULL;
  END IF;

  -- Top collections by total participants across active bytes
  WITH agg AS (
    SELECT b.collection_id,
           SUM(COALESCE(b.current_participants, 0)) AS total_participants,
           COUNT(*) AS bytes_count
    FROM bytes b
    WHERE b.is_active IS TRUE
      AND b.collection_id IS NOT NULL
      AND (v_type IS NULL OR b.type = v_type)
    GROUP BY b.collection_id
  ), topc AS (
    SELECT a.*, c.title, c.image_url
    FROM agg a
    JOIN byte_collections c ON c.id = a.collection_id
    WHERE c.is_public IS TRUE
    ORDER BY a.total_participants DESC NULLS LAST
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(json_build_object(
      'id', collection_id,
      'title', title,
      'image_url', image_url,
      'total_participants', total_participants,
      'bytes_count', bytes_count
  )), '[]'::json)
  INTO v_collections
  FROM topc;

  -- Featured bytes
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE AND b.is_featured IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_featured FROM q;

  -- Hot bytes (most participants)
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.current_participants DESC NULLS LAST, b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_hot FROM q;

  -- Highest rewards
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.stardust_reward DESC NULLS LAST, b.created_at DESC
    LIMIT p_section_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_highest FROM q;

  -- Latest
  WITH q AS (
    SELECT b.*, s.star_name, s.display_name, s.avatar, c.image_url AS preview_image_url
    FROM bytes b
    JOIN stars s ON s.id = b.creator_id
    LEFT JOIN byte_collections c ON c.id = b.collection_id
    WHERE b.is_active IS TRUE
      AND (v_type IS NULL OR b.type = v_type)
    ORDER BY b.created_at DESC
    LIMIT p_latest_limit
  )
  SELECT COALESCE(json_agg(row_to_json(q)), '[]'::json) INTO v_latest FROM q;

  RETURN json_build_object(
    'success', true,
    'collections', v_collections,
    'featured', v_featured,
    'hot', v_hot,
    'highest', v_highest,
    'latest', v_latest
  );
EXCEPTION WHEN OTHERS THEN
  RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.handle_byte_expiration()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
BEGIN
  -- Handle different recurrence types
  IF NEW.recurrence_type = 'never' THEN
    -- Never expires - set expires_at to NULL
    IF TG_OP = 'INSERT' AND NEW.expires_at IS NULL THEN
      NEW.expires_at := NULL;
    END IF;
  ELSIF NEW.recurrence_type = 'once' THEN
    -- Expires once after duration_days - set expires_at to created_at + duration_days
    IF TG_OP = 'INSERT' AND NEW.expires_at IS NULL THEN
      NEW.expires_at := COALESCE(NEW.created_at, NOW()) + make_interval(days => COALESCE(NEW.duration_days, 7));
    END IF;
  ELSE
    -- For recurring bytes (daily, weekly, monthly, custom), calculate expires_at for the first instance
    IF TG_OP = 'INSERT' AND NEW.expires_at IS NULL THEN
      NEW.expires_at := COALESCE(NEW.created_at, NOW()) + make_interval(days => COALESCE(NEW.duration_days, 7));
    END IF;
  END IF;
  
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION public.create_next_byte_instance()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
DECLARE
  v_next_start TIMESTAMPTZ;
  v_next_end   TIMESTAMPTZ;
  v_inst_no    INTEGER;
  v_duration   INTERVAL;
  v_recurrence_type byte_recurrence;
  v_custom_days INTEGER;
  v_recurrence_interval INTERVAL;
BEGIN
  -- Trigger on update of byte_instances; when an instance is set inactive/ended and byte is recurring, spawn next
  IF TG_OP = 'UPDATE' AND NEW.is_active = false AND OLD.is_active = true THEN
    -- Fetch byte info
    SELECT b.duration_days, b.recurrence_type, b.custom_recurrence_days
    INTO v_duration, v_recurrence_type, v_custom_days
    FROM bytes b WHERE b.id = NEW.byte_id;

    -- Skip if not a truly recurring byte
    IF v_recurrence_type IN ('once', 'never') THEN
      RETURN NEW;
    END IF;

    -- Calculate recurrence interval
    v_recurrence_interval := CASE v_recurrence_type
      WHEN 'daily' THEN INTERVAL '1 day'
      WHEN 'weekly' THEN INTERVAL '1 week'
      WHEN 'monthly' THEN INTERVAL '1 month'
      WHEN 'custom' THEN make_interval(days => COALESCE(v_custom_days, 1))
      ELSE INTERVAL '1 week' -- fallback
    END;

    v_inst_no := NEW.instance_number + 1;
    v_next_start := NEW.end_time;
    v_next_end := v_next_start + make_interval(days => COALESCE(v_duration, 7));

    INSERT INTO byte_instances(id, byte_id, instance_number, start_time, end_time, is_active, participants_count, completions_count)
    VALUES (uuid_generate_v4(), NEW.byte_id, v_inst_no, v_next_start, v_next_end, true, 0, 0)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN NEW;
END;
$function$


CREATE OR REPLACE FUNCTION public.close_expired_instances()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_closed_count INTEGER := 0;
BEGIN
  -- Close expired instances
  UPDATE byte_instances
  SET is_active = false
  WHERE is_active = true 
    AND end_time <= NOW();
  
  GET DIAGNOSTICS v_closed_count = ROW_COUNT;
  
  RETURN v_closed_count;
END;
$function$


CREATE OR REPLACE FUNCTION public.get_rewards(p_limit integer DEFAULT 50, p_offset integer DEFAULT 0, p_only_active boolean DEFAULT true)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
	v_items JSON;
BEGIN
	WITH base AS (
		SELECT r.*, s.star_name, s.display_name, s.avatar
		FROM rewards r
		LEFT JOIN stars s ON s.id = r.lister_id
		WHERE (NOT p_only_active OR r.is_active IS TRUE)
		ORDER BY r.created_at DESC
		OFFSET p_offset
		LIMIT p_limit
	)
	SELECT COALESCE(
		json_agg(
			json_build_object(
				'id', b.id,
				'title', b.title,
				'description', b.description,
				'price', b.price,
				'type', b.type,
				'image_url', COALESCE(b.image_url, ARRAY[]::text[]),
				'is_active', b.is_active,
				'usage_type', b.usage_type,
				'delivery_type', b.delivery_type,
				'delivery_instructions', b.delivery_instructions,
				'delivery_data', b.delivery_data,
				'lister_id', b.lister_id,
				'lister_display_name', b.display_name,
				'lister_star_name', b.star_name,
				'lister_avatar_url', b.avatar
			)
		), '[]'::json
	) INTO v_items FROM base b;

	RETURN json_build_object('success', true, 'items', v_items);

EXCEPTION WHEN OTHERS THEN
	RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.authenticate_user(p_identifier text, p_password text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_result JSON;
BEGIN
  -- No expiry cleanup needed; we don't store email verification expiry

  -- Find user by email or username
  SELECT * INTO v_user
  FROM stars
  WHERE email = p_identifier OR star_name = p_identifier;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'No user found with this email or username'
    );
  END IF;

  -- Check if user is verified (email verified or overall verified)
  IF NOT (v_user.is_verified OR v_user.email_verified) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Please verify your account before logging in',
      'requires_verification', true
    );
  END IF;

  -- Verify password
  IF NOT (v_user.password_hash = crypt(p_password, v_user.password_hash)) THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Incorrect password'
    );
  END IF;

  -- Update last login timestamp
  UPDATE stars 
  SET last_active_at = NOW(), updated_at = NOW() 
  WHERE id = v_user.id;

  -- Return success with user data (standard shape)
  RETURN json_build_object(
    'success', true,
    'user', json_build_object(
      'id', v_user.id,
      'email', v_user.email,
      'star_name', v_user.star_name,
      'avatar', v_user.avatar,
      'bio', v_user.bio,
      'stardust', v_user.stardust,
      'level', v_user.level,
      'display_name', v_user.display_name,
      'total_bytes_completed', v_user.total_bytes_completed,
      'current_streak', v_user.current_streak,
      'longest_streak', v_user.longest_streak,
      'is_premium', v_user.is_premium
    )
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.verify_user_email(p_identifier text, p_verification_code text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
BEGIN
  -- Find user with verification code by email or username
  SELECT * INTO v_user
  FROM stars
  WHERE (email = p_identifier OR star_name = p_identifier);

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not found'
    );
  END IF;

  IF v_user.email_verified THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Account is already verified'
    );
  END IF;

  IF v_user.email_verification_token IS NULL OR v_user.email_verification_token != p_verification_code THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid verification code'
    );
  END IF;

  -- Enforce 15-minute expiry using token issuance timestamp (updated_at)
  IF v_user.updated_at IS NULL OR (NOW() > v_user.updated_at + INTERVAL '15 minutes') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Verification code has expired'
    );
  END IF;

  -- Update user as verified
  UPDATE stars
  SET 
    email_verified = true,
    is_verified = true,
  stardust = COALESCE(stardust, 0) + 50,
  level = GREATEST(COALESCE(level, 0), 1),
    email_verification_token = NULL,
    updated_at = NOW()
  WHERE id = v_user.id;

  RETURN json_build_object(
    'success', true,
    'message', 'Account verified successfully'
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.resend_verification_code(p_identifier text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_verification_code TEXT;
BEGIN
  -- Check if user exists and is not verified (by email or username)
  SELECT * INTO v_user
  FROM stars
  WHERE (email = p_identifier OR star_name = p_identifier) 
  AND email_verified = false;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not found or already verified'
    );
  END IF;

  -- Enforce 15-minute cooldown since last token issuance (using updated_at)
  IF v_user.updated_at IS NOT NULL AND (NOW() < v_user.updated_at + INTERVAL '15 minutes') THEN
    RETURN json_build_object(
      'success', false,
      'error', 'A verification code was recently sent. Please wait 15 minutes before requesting a new one.'
    );
  END IF;

  -- Generate new 6-character alphanumeric verification code
  v_verification_code := (
    SELECT string_agg(
      substr('ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789', (floor(random()*36)::int + 1), 1),
      ''
    )
    FROM generate_series(1,6)
  );

  -- Update verification code and expiry
  UPDATE stars
  SET 
    email_verification_token = v_verification_code,
    updated_at = NOW()
  WHERE id = v_user.id;

  RETURN json_build_object(
    'success', true,
    'verification_code', v_verification_code,
  'email', v_user.email,
  'username', v_user.star_name,
    'message', 'Verification code sent successfully'
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.initiate_password_reset(p_identifier text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_verification_code TEXT;
BEGIN
  -- Check if user exists and is verified (by email or username)
  SELECT * INTO v_user
  FROM stars
  WHERE (email = p_identifier OR star_name = p_identifier) 
  AND (is_verified = true OR email_verified = true);

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not found or account not verified'
    );
  END IF;

  -- Check if current verification code has not expired yet (prevent spam)
  IF v_user.password_reset_expires IS NOT NULL AND v_user.password_reset_expires > NOW() THEN
    RETURN json_build_object(
      'success', false,
      'error', 'A password reset code was recently sent. Please wait before requesting a new one.'
    );
  END IF;

  -- Generate secure URL-safe token (hex) for password reset link
  v_verification_code := encode(gen_random_bytes(24), 'hex');

  -- Update verification code and expiry
  UPDATE stars
  SET 
    password_reset_token = v_verification_code,
    password_reset_expires = NOW() + INTERVAL '15 minutes',
    updated_at = NOW()
  WHERE id = v_user.id;

  RETURN json_build_object(
    'success', true,
    'verification_code', v_verification_code,
    'email', v_user.email,
    'username', v_user.star_name,
    'message', 'Password reset link sent successfully'
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.reset_password(p_identifier text, p_new_password text, p_verification_code text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_password_hash TEXT;
BEGIN
  -- Find user: if identifier provided, use it; otherwise resolve by token only
  IF p_identifier IS NOT NULL AND length(trim(p_identifier)) > 0 THEN
    SELECT * INTO v_user
    FROM stars
    WHERE (email = p_identifier OR star_name = p_identifier);
  ELSE
    SELECT * INTO v_user
    FROM stars
    WHERE password_reset_token = p_verification_code;
  END IF;

  IF NOT FOUND THEN
    RETURN json_build_object(
      'success', false,
      'error', 'User not found'
    );
  END IF;

  IF v_user.password_reset_token IS NULL OR v_user.password_reset_token != p_verification_code THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Invalid verification code'
    );
  END IF;

  IF v_user.password_reset_expires IS NULL OR NOW() > v_user.password_reset_expires THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Verification code has expired'
    );
  END IF;

  -- Hash new password
  v_password_hash := crypt(p_new_password, gen_salt('bf', 12));

  -- Update password and clear verification code
  UPDATE stars
  SET 
    password_hash = v_password_hash,
    password_reset_token = NULL,
    password_reset_expires = NULL,
    updated_at = NOW()
  WHERE id = v_user.id;

  RETURN json_build_object(
    'success', true,
    'message', 'Password reset successfully'
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.create_or_update_social_user(p_email text, p_name text, p_image text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user RECORD;
  v_star_name TEXT;
  v_hash_id TEXT;
  v_is_new_user BOOLEAN := false;
  v_result JSON;
  v_base TEXT;
  v_candidate TEXT;
  v_suffix TEXT;
BEGIN
  -- Check if user exists
  SELECT * INTO v_user FROM stars WHERE email = p_email;

  IF FOUND THEN
    -- Update existing user's avatar if provided and current avatar is default
    IF p_image IS NOT NULL AND (v_user.avatar IS NULL OR v_user.avatar = '/placeholder-star.jpg') THEN
      UPDATE stars
      SET 
        avatar = p_image,
        updated_at = NOW()
      WHERE id = v_user.id;
      
      v_user.avatar := p_image;
    END IF;

    -- If the existing account was not previously verified, mark it verified and grant reward
    IF NOT (v_user.is_verified OR v_user.email_verified) THEN
      UPDATE stars
      SET
        email_verified = true,
        is_verified = true,
        stardust = COALESCE(stardust, 0) + 50,
        level = GREATEST(COALESCE(level, 0), 1),
        updated_at = NOW()
      WHERE id = v_user.id;

      -- refresh v_user after update
      SELECT * INTO v_user FROM stars WHERE id = v_user.id;
    END IF;

    -- Return existing user (standard shape)
    RETURN json_build_object(
      'success', true,
      'user', json_build_object(
        'id', v_user.id,
        'email', v_user.email,
        'star_name', v_user.star_name,
        'avatar', v_user.avatar,
        'bio', v_user.bio,
        'stardust', v_user.stardust,
        'level', v_user.level,
        'display_name', v_user.display_name,
        'total_bytes_completed', v_user.total_bytes_completed,
        'current_streak', v_user.current_streak,
        'longest_streak', v_user.longest_streak,
        'is_premium', v_user.is_premium
      ),
      'is_new_user', false
    );
  END IF;

  -- Create new user from social login
  v_is_new_user := true;
  
  -- Generate unique star_name from social name
  v_star_name := lower(regexp_replace(p_name, '[^a-zA-Z0-9]', '', 'g'));
  IF length(v_star_name) < 3 THEN
    v_star_name := 'user' || floor(random() * 10000)::text;
  END IF;
  
  -- Ensure username is unique; if taken, append '-' + 5-digit random number
  v_base := v_star_name;
  IF EXISTS (SELECT 1 FROM stars WHERE lower(star_name) = lower(v_base)) THEN
    LOOP
      v_suffix := '-' || lpad((floor(random()*100000)::int)::text, 5, '0');
      v_candidate := v_base || v_suffix;
      EXIT WHEN NOT EXISTS (
        SELECT 1 FROM stars WHERE lower(star_name) = lower(v_candidate)
      );
    END LOOP;
    v_star_name := v_candidate;
  END IF;

  -- Insert new user
  INSERT INTO stars (
    email,
    password_hash,
    star_name,
    avatar,
    email_verified,
    is_verified,
  stardust,
    level
  ) VALUES (
    p_email,
    '', -- Social users don't need password
    v_star_name,
    COALESCE(p_image, '/placeholder-star.jpg'),
    true, -- Social accounts are auto-verified
    true,
  50,
    1
  ) RETURNING * INTO v_user;

  -- Return new user data (standard shape)
  RETURN json_build_object(
    'success', true,
    'user', json_build_object(
      'id', v_user.id,
      'email', v_user.email,
      'star_name', v_user.star_name,
      'avatar', v_user.avatar,
      'bio', v_user.bio,
      'stardust', v_user.stardust,
      'level', v_user.level,
      'display_name', v_user.display_name,
      'total_bytes_completed', v_user.total_bytes_completed,
      'current_streak', v_user.current_streak,
      'longest_streak', v_user.longest_streak,
      'is_premium', v_user.is_premium
    ),
    'is_new_user', true
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', SQLERRM
    );
END;
$function$


CREATE OR REPLACE FUNCTION public.submit_byte_proof(p_byte_id uuid, p_star_id uuid, p_proof_text text DEFAULT NULL::text, p_proof_image_url text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_participation RECORD;
  v_byte RECORD;
  v_proof_id UUID;
  v_next_proof_number INTEGER;
BEGIN
  -- Validate inputs
  IF (p_proof_text IS NULL OR trim(p_proof_text) = '') AND p_proof_image_url IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Proof text or image is required');
  END IF;
  
  -- Get byte details
  SELECT * INTO v_byte FROM bytes WHERE id = p_byte_id AND is_active = true;
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found or inactive');
  END IF;
  
  -- Get participation details
  SELECT * INTO v_participation 
  FROM byte_participants 
  WHERE byte_id = p_byte_id AND star_id = p_star_id AND status = 'active';
  
  IF NOT FOUND THEN
    RETURN json_build_object('success', false, 'error', 'You are not participating in this byte');
  END IF;
  
  -- Check if user has already submitted required number of proofs
  IF v_participation.current_proof_count >= v_participation.required_proof_count THEN
    RETURN json_build_object('success', false, 'error', 'You have already submitted the required number of proofs');
  END IF;
  
  -- Get next proof number
  v_next_proof_number := v_participation.current_proof_count + 1;
  
  -- Insert proof
  INSERT INTO byte_proofs (
    participant_id,
    proof_number,
    proof_text,
    proof_image_url,
    is_approved
  ) VALUES (
    v_participation.id,
    v_next_proof_number,
    CASE WHEN p_proof_text IS NOT NULL THEN trim(p_proof_text) ELSE NULL END,
    p_proof_image_url,
    v_byte.auto_approve
  ) RETURNING id INTO v_proof_id;
  
  -- Update participation proof count
  UPDATE byte_participants 
  SET current_proof_count = current_proof_count + 1
  WHERE id = v_participation.id;
  
  -- Check if participation is now complete
  IF v_next_proof_number >= v_participation.required_proof_count THEN
    UPDATE byte_participants 
    SET 
      status = 'completed',
      completed_at = NOW(),
      stardust_earned = v_byte.stardust_reward
    WHERE id = v_participation.id;
    
    -- Update star's stardust and completion count
    UPDATE stars 
    SET 
      stardust = stardust + v_byte.stardust_reward,
      total_bytes_completed = total_bytes_completed + 1
    WHERE id = p_star_id;
    
    -- Update byte completion count
    UPDATE bytes 
    SET completions_count = completions_count + 1
    WHERE id = p_byte_id;
    
    -- Create stardust transaction
    INSERT INTO stardust_transactions (
      star_id,
      transaction_type,
      amount,
      description,
      reference_id
    ) VALUES (
      p_star_id,
      'byte_completion',
      v_byte.stardust_reward,
      'Completed byte: ' || v_byte.title,
      p_byte_id
    );
  END IF;
  
  RETURN json_build_object(
    'success', true,
    'message', CASE 
      WHEN v_next_proof_number >= v_participation.required_proof_count THEN
        'Proof submitted successfully! Byte completed and stardust earned!'
      ELSE
        'Proof submitted successfully!'
    END,
    'proof_id', v_proof_id,
    'is_completed', v_next_proof_number >= v_participation.required_proof_count
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_regret(p_star_id uuid, p_content text, p_byte_id uuid DEFAULT NULL::uuid, p_title text DEFAULT NULL::text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_regret_id UUID;
BEGIN
  -- Validate inputs
  IF p_content IS NULL OR trim(p_content) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Content cannot be empty');
  END IF;
  
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  -- Check if byte exists (if provided)
  IF p_byte_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bytes WHERE id = p_byte_id) THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found');
  END IF;
  
  -- Insert regret
  INSERT INTO regrets (
    star_id,
    byte_id,
    title,
    content
  ) VALUES (
    p_star_id,
    p_byte_id,
    CASE WHEN p_title IS NOT NULL THEN trim(p_title) ELSE NULL END,
    trim(p_content)
  ) RETURNING id INTO v_regret_id;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Regret created successfully!',
    'regret_id', v_regret_id
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_user_created_bytes(p_star_id uuid, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_bytes JSON;
BEGIN
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  SELECT json_agg(
    json_build_object(
      'id', b.id,
      'title', b.title,
      'description', b.description,
      'type', b.type,
      'category', b.category,
      'difficulty', b.difficulty,
      'stardust_reward', b.stardust_reward,
      'estimated_duration_minutes', b.estimated_duration_minutes,
      'max_participants', b.max_participants,
      'current_participants', b.current_participants,
      'requires_proof', b.requires_proof,
      'auto_approve', b.auto_approve,
      'required_proofs_count', b.required_proofs_count,
      'tags', b.tags,
      'is_active', b.is_active,
      'is_featured', b.is_featured,
      'duration_days', b.duration_days,
      'completions_count', b.completions_count,
      'expires_at', b.expires_at,
      'preview_image_url', b.preview_image_url,
      'created_at', b.created_at,
      'updated_at', b.updated_at
    ) ORDER BY b.created_at DESC
  ) INTO v_bytes
  FROM bytes b
  WHERE b.creator_id = p_star_id
  LIMIT p_limit OFFSET p_offset;
  
  RETURN json_build_object(
    'success', true,
    'bytes', COALESCE(v_bytes, '[]'::json)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_bytes_list(p_category byte_category DEFAULT NULL::byte_category, p_difficulty byte_difficulty DEFAULT NULL::byte_difficulty, p_type byte_type DEFAULT NULL::byte_type, p_requires_proof boolean DEFAULT NULL::boolean, p_search_query text DEFAULT NULL::text, p_limit integer DEFAULT 20, p_offset integer DEFAULT 0, p_requesting_star_id uuid DEFAULT NULL::uuid)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_bytes JSON;
  v_search_condition TEXT;
BEGIN
  -- Build search condition
  v_search_condition := CASE 
    WHEN p_search_query IS NOT NULL AND trim(p_search_query) != '' THEN
      ' AND (b.title ILIKE ''%' || trim(p_search_query) || '%'' OR b.description ILIKE ''%' || trim(p_search_query) || '%'')'
    ELSE ''
  END;
  
  EXECUTE format('
    SELECT json_agg(
      json_build_object(
        ''id'', b.id,
        ''title'', b.title,
        ''description'', b.description,
        ''type'', b.type,
        ''category'', b.category,
        ''difficulty'', b.difficulty,
        ''stardust_reward'', b.stardust_reward,
        ''estimated_duration_minutes'', b.estimated_duration_minutes,
        ''max_participants'', b.max_participants,
        ''current_participants'', b.current_participants,
        ''requires_proof'', b.requires_proof,
        ''duration_days'', b.duration_days,
        ''expires_at'', b.expires_at,
        ''preview_image_url'', b.preview_image_url,
        ''created_at'', b.created_at,
        ''tags'', b.tags,
        ''recurrence_type'', b.recurrence_type,
        ''custom_recurrence_days'', b.custom_recurrence_days,
        ''is_active'', b.is_active,
        ''challenge_type'', b.type,
        ''completions_count'', COALESCE(completion_stats.completions_count, 0),
        ''creator'', json_build_object(
          ''star_name'', s.star_name,
          ''display_name'', s.display_name,
          ''avatar'', s.avatar,
          ''is_verified'', s.is_verified,
          ''level'', s.level
        ),
        ''user_participation'', CASE 
          WHEN bp.id IS NOT NULL THEN
            json_build_object(
              ''status'', bp.status,
              ''joined_at'', bp.joined_at,
              ''progress_percentage'', CASE 
                WHEN bp.required_proof_count > 0 THEN 
                  (bp.current_proof_count::float / bp.required_proof_count::float * 100)::integer
                ELSE 0
              END
            )
          ELSE NULL
        END
      ) ORDER BY 
        CASE WHEN b.is_featured THEN 0 ELSE 1 END,
        b.created_at DESC
    )
    FROM bytes b
    JOIN stars s ON b.creator_id = s.id
    LEFT JOIN byte_participants bp ON (b.id = bp.byte_id AND bp.star_id = $7)
    LEFT JOIN (
      SELECT 
        byte_id,
        COUNT(*) as completions_count
      FROM byte_participants 
      WHERE status = ''completed''
      GROUP BY byte_id
    ) completion_stats ON b.id = completion_stats.byte_id
    WHERE b.is_active = true
      AND ($1 IS NULL OR b.category = $1)
      AND ($2 IS NULL OR b.difficulty = $2)
      AND ($3 IS NULL OR b.type = $3)
      AND ($4 IS NULL OR b.requires_proof = $4)
      AND (b.expires_at IS NULL OR b.expires_at > NOW())
      %s
    LIMIT $5 OFFSET $6
  ', v_search_condition) 
  INTO v_bytes
  USING p_category, p_difficulty, p_type, p_requires_proof, p_limit, p_offset, p_requesting_star_id;
  
  RETURN json_build_object(
    'success', true,
    'bytes', COALESCE(v_bytes, '[]'::json)
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.update_byte_status(p_byte_id uuid, p_creator_id uuid, p_is_active boolean)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  -- Check if byte exists and belongs to creator
  IF NOT EXISTS (
    SELECT 1 FROM bytes 
    WHERE id = p_byte_id AND creator_id = p_creator_id
  ) THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found or access denied');
  END IF;
  
  -- Update byte status
  UPDATE bytes 
  SET is_active = p_is_active, updated_at = NOW()
  WHERE id = p_byte_id;
  
  RETURN json_build_object(
    'success', true,
    'message', CASE 
      WHEN p_is_active THEN 'Byte activated successfully'
      ELSE 'Byte deactivated successfully'
    END
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.create_progress_note(p_star_id uuid, p_title text, p_content text, p_byte_id uuid DEFAULT NULL::uuid, p_image_url text DEFAULT NULL::text, p_is_question boolean DEFAULT false)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_note_id UUID;
BEGIN
  -- Validate inputs
  IF p_title IS NULL OR trim(p_title) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Title cannot be empty');
  END IF;
  
  IF p_content IS NULL OR trim(p_content) = '' THEN
    RETURN json_build_object('success', false, 'error', 'Content cannot be empty');
  END IF;
  
  -- Check if star exists
  IF NOT EXISTS (SELECT 1 FROM stars WHERE id = p_star_id) THEN
    RETURN json_build_object('success', false, 'error', 'Star not found');
  END IF;
  
  -- Check if byte exists (if provided)
  IF p_byte_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM bytes WHERE id = p_byte_id AND is_active = true) THEN
    RETURN json_build_object('success', false, 'error', 'Byte not found or inactive');
  END IF;
  
  -- Insert progress note
  INSERT INTO progress_notes (
    star_id,
    byte_id,
    title,
    content,
    image_url,
    is_question
  ) VALUES (
    p_star_id,
    p_byte_id,
    trim(p_title),
    trim(p_content),
    p_image_url,
    p_is_question
  ) RETURNING id INTO v_note_id;
  
  -- Update star's note count
  UPDATE stars 
  SET total_notes_created = total_notes_created + 1
  WHERE id = p_star_id;
  
  RETURN json_build_object(
    'success', true,
    'message', 'Progress note created successfully!',
    'note_id', v_note_id
  );
  
EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object('success', false, 'error', SQLERRM);
END;
$function$


CREATE OR REPLACE FUNCTION public.get_form_options()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_result JSON;
BEGIN
  SELECT json_build_object(
    'byte_types', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'byte_type'),
    'byte_categories', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'byte_category'),
    'byte_difficulties', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'byte_difficulty'),
    'byte_recurrences', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'byte_recurrence'),
    'reward_types', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'reward_type'),
    'reward_delivery_types', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'reward_delivery'),
    'reward_usage_types', (SELECT json_agg(enumlabel ORDER BY enumsortorder) FROM pg_enum e JOIN pg_type t ON e.enumtypid = t.oid WHERE t.typname = 'reward_usage_type')
  ) INTO v_result;

  RETURN json_build_object(
    'success', true,
    'options', v_result
  );

EXCEPTION
  WHEN OTHERS THEN
    RETURN json_build_object(
      'success', false,
      'error', 'Failed to get form options: ' || SQLERRM
    );
END;
$function$

CREATE TABLE byte_collections (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    title text NOT NULL,
    description text,
    is_public boolean DEFAULT true,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    image_url text
);

CREATE TABLE byte_instances (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    byte_id uuid NOT NULL,
    instance_number integer NOT NULL,
    start_time timestamp with time zone NOT NULL,
    end_time timestamp with time zone NOT NULL,
    is_active boolean DEFAULT true,
    participants_count integer DEFAULT 0,
    completions_count integer DEFAULT 0,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE byte_participants (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    byte_id uuid NOT NULL,
    byte_instance_id uuid,
    star_id uuid NOT NULL,
    status participant_status DEFAULT 'active'::participant_status,
    joined_at timestamp with time zone DEFAULT now(),
    completed_at timestamp with time zone,
    abandoned_at timestamp with time zone,
    stardust_earned integer DEFAULT 0,
    got_bonus boolean DEFAULT false,
    current_proof_count integer DEFAULT 0,
    required_proof_count integer DEFAULT 1,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE byte_proofs (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    participant_id uuid NOT NULL,
    proof_number integer NOT NULL,
    proof_text text,
    proof_image_url text,
    submitted_at timestamp with time zone DEFAULT now(),
    is_approved boolean DEFAULT false,
    approved_at timestamp with time zone,
    approved_by uuid,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE bytes (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    creator_id uuid NOT NULL,
    title text NOT NULL,
    description text NOT NULL,
    type byte_type NOT NULL,
    category byte_category NOT NULL,
    difficulty byte_difficulty DEFAULT 'medium'::byte_difficulty,
    stardust_reward integer DEFAULT 10,
    bonus_stardust integer DEFAULT 10,
    bonus_recipients_count integer DEFAULT 0,
    max_bonus_recipients integer DEFAULT 10,
    estimated_duration_minutes integer DEFAULT 30,
    max_participants integer,
    current_participants integer DEFAULT 0,
    requires_proof boolean DEFAULT true,
    auto_approve boolean DEFAULT false,
    proof_instructions text,
    required_proofs_count integer DEFAULT 1,
    tags text[],
    is_active boolean DEFAULT true,
    is_featured boolean DEFAULT false,
    recurrence_type byte_recurrence DEFAULT 'daily'::byte_recurrence,
    custom_recurrence_days integer,
    duration_days integer DEFAULT 7,
    completions_count integer DEFAULT 0,
    expires_at timestamp with time zone,
    preview_image_url text[],
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    embedding vector(384),
    collection_id uuid
);

CREATE TABLE comments (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    byte_id uuid,
    note_id uuid,
    content text NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE likes (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    byte_id uuid,
    note_id uuid,
    comment_id uuid,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE progress_notes (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    byte_id uuid,
    title text NOT NULL,
    content text NOT NULL,
    image_url text,
    note_type note_type DEFAULT 'progress_note'::note_type,
    is_question boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    embedding vector(384)
);

CREATE TABLE regrets (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    byte_id uuid,
    title text,
    content text NOT NULL,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    embedding vector(384)
);

CREATE TABLE rewards (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    lister_id uuid NOT NULL,
    title text NOT NULL,
    description text NOT NULL,
    price integer NOT NULL,
    type reward_type NOT NULL,
    image_url text[],
    is_active boolean DEFAULT true,
    usage_type reward_usage_type NOT NULL DEFAULT 'single_use'::reward_usage_type,
    delivery_type reward_delivery NOT NULL DEFAULT 'code'::reward_delivery,
    delivery_data jsonb NOT NULL DEFAULT '[]'::jsonb,
    delivery_instructions text,
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now()
);

CREATE TABLE star_follows (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    follower_id uuid NOT NULL,
    following_id uuid NOT NULL,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE star_notifications (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    type text NOT NULL,
    title text NOT NULL,
    message text NOT NULL,
    reference_id uuid,
    is_read boolean DEFAULT false,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE stardust_transactions (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    star_id uuid NOT NULL,
    transaction_type transaction_type NOT NULL,
    amount integer NOT NULL,
    description text,
    reference_id uuid,
    meta jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamp with time zone DEFAULT now()
);

CREATE TABLE stars (
    id uuid NOT NULL DEFAULT uuid_generate_v4(),
    email text NOT NULL,
    star_name text NOT NULL,
    display_name text,
    password_hash text NOT NULL,
    email_verified boolean DEFAULT false,
    email_verification_token text,
    password_reset_token text,
    password_reset_expires timestamp with time zone,
    avatar text,
    bio text,
    stardust integer DEFAULT 0,
    level integer DEFAULT 0,
    total_bytes_completed integer DEFAULT 0,
    total_bytes_created integer DEFAULT 0,
    total_notes_created integer DEFAULT 0,
    current_streak integer DEFAULT 0,
    longest_streak integer DEFAULT 0,
    is_verified boolean DEFAULT false,
    is_premium boolean DEFAULT false,
    last_active_at timestamp with time zone DEFAULT now(),
    created_at timestamp with time zone DEFAULT now(),
    updated_at timestamp with time zone DEFAULT now(),
    embedding vector(384)
);
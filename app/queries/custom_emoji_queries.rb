# frozen_string_literal: true

module CustomEmojiQueries
  extend Qsql::Queries

  Count = value 'SELECT count(*) FROM custom_emojis'
  Find = one 'SELECT * FROM custom_emojis WHERE id = :id'
  FindLocal = one 'SELECT * FROM custom_emojis WHERE id = :id AND domain IS NULL'
  Selected = many(<<~SQL).skip_if_empty(:ids)
    SELECT * FROM custom_emojis WHERE id = ANY(:ids::bigint[]) ORDER BY domain, shortcode, id
  SQL
  LocalCounterparts = many(<<~SQL).skip_if_empty(:shortcodes)
    SELECT * FROM custom_emojis WHERE domain IS NULL AND shortcode = ANY(:shortcodes::text[])
  SQL
  ByShortcode = one <<~SQL
    SELECT * FROM custom_emojis WHERE shortcode = :shortcode AND domain IS NOT DISTINCT FROM :domain::text LIMIT 1
  SQL
  ShortcodeTaken = value <<~SQL
    SELECT EXISTS (
      SELECT 1 FROM custom_emojis WHERE shortcode = :shortcode
        AND domain IS NOT DISTINCT FROM :domain::text AND id IS DISTINCT FROM :id::bigint
    )
  SQL
  Reaction = one <<~SQL
    SELECT * FROM custom_emojis WHERE domain IS NULL AND NOT disabled AND shortcode = :shortcode ORDER BY id LIMIT 1
  SQL
  ImportMatch = one <<~SQL
    SELECT * FROM custom_emojis WHERE domain IS NULL AND lower(shortcode) = lower(:shortcode) ORDER BY shortcode, id LIMIT 1
  SQL

  fragment :matching, 'FROM custom_emojis WHERE TRUE /*local*/ /*remote*/ /*domain*/ /*pattern*/'
  MatchingCount = value 'SELECT count(*) {matching}'
  Page = many 'SELECT * {matching} /*order*/ LIMIT :limit OFFSET :offset'
  [MatchingCount, Page].each do |query|
    query.optional(:local, 'AND domain IS NULL')
      .optional(:remote, 'AND domain IS NOT NULL')
      .optional(:domain, 'AND domain = :domain')
      .optional(:pattern, 'AND shortcode ILIKE :pattern')
  end
  Page.optional(:alphabetic, order: 'ORDER BY domain, shortcode, id')
    .optional(:category_order, order: <<~SQL.squish)
      ORDER BY (SELECT name FROM custom_emoji_categories WHERE id = custom_emojis.category_id) ASC NULLS FIRST,
        shortcode ASC, id ASC
    SQL

  Insert = one <<~SQL
    INSERT INTO custom_emojis (disabled, domain, image_content_type, image_file_name, image_file_size,
                               image_remote_url, image_storage_schema_version, image_updated_at,
                               shortcode, uri, visible_in_picker, category_id, created_at, updated_at)
    VALUES (:disabled, :domain, :image_content_type, :image_file_name, :image_file_size,
            :image_remote_url, :image_storage_schema_version, :image_updated_at,
            :shortcode, :uri, :visible_in_picker, :category_id, :created_at, :updated_at)
    RETURNING *
  SQL
  Update = one <<~SQL
    UPDATE custom_emojis SET disabled = :disabled, domain = :domain, image_content_type = :image_content_type,
      image_file_name = :image_file_name, image_file_size = :image_file_size, image_remote_url = :image_remote_url,
      image_storage_schema_version = :image_storage_schema_version, image_updated_at = :image_updated_at,
      shortcode = :shortcode, uri = :uri, visible_in_picker = :visible_in_picker, category_id = :category_id,
      updated_at = :updated_at
    WHERE id = :id RETURNING *
  SQL
  Delete = exec 'DELETE FROM custom_emojis WHERE id = :id'
end

# frozen_string_literal: true

module PreviewCardQueries
  extend Qsql::Queries

  fragment :cached_before, <<~SQL
    FROM preview_cards WHERE image_file_name IS NOT NULL AND image_file_name <> ''
      AND updated_at < :before /*link_only*/
  SQL

  CachedCount = value 'SELECT COUNT(*) {cached_before}'
  CachedBatch = many 'SELECT * {cached_before} /*after*/ ORDER BY id ASC LIMIT :limit'
  [CachedCount, CachedBatch].each { |query| query.optional(:link_only, 'AND type = 0') }
  CachedBatch.optional(:after, 'AND id > :after_id')

  LinkedUrlsForStatus = column <<~SQL
    SELECT pc.url FROM preview_cards pc
    JOIN preview_cards_statuses p ON p.preview_card_id = pc.id
    WHERE p.status_id = :status_id ORDER BY pc.id
  SQL

  StorageBytes = value 'SELECT COALESCE(SUM(image_file_size), 0) FROM preview_cards'
  UrlTaken = value 'SELECT EXISTS (SELECT 1 FROM preview_cards WHERE url = :url AND id IS DISTINCT FROM :id::bigint)'

  DeleteStatusLinks = exec 'DELETE FROM preview_cards_statuses WHERE preview_card_id = :id'

  ClearImages = exec <<~SQL
    UPDATE preview_cards SET image_file_name = NULL, image_content_type = NULL, image_file_size = NULL, image_updated_at = NULL
    WHERE id = ANY(:ids::bigint[])
  SQL
end

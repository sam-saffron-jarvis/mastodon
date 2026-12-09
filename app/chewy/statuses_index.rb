# frozen_string_literal: true

class StatusesIndex < Chewy::Index
  include DatetimeClampingConcern

  settings index: index_preset(refresh_interval: '30s', number_of_shards: 5), analysis: {
    filter: {
      english_stop: {
        type: 'stop',
        stopwords: '_english_',
      },

      english_stemmer: {
        type: 'stemmer',
        language: 'english',
      },

      english_possessive_stemmer: {
        type: 'stemmer',
        language: 'possessive_english',
      },
    },

    analyzer: {
      verbatim: {
        tokenizer: 'uax_url_email',
        filter: %w(lowercase),
      },

      content: {
        tokenizer: 'standard',
        filter: %w(
          lowercase
          asciifolding
          cjk_width
          elision
          english_possessive_stemmer
          english_stop
          english_stemmer
        ),
      },

      hashtag: {
        tokenizer: 'keyword',
        filter: %w(
          word_delimiter_graph
          lowercase
          asciifolding
          cjk_width
        ),
      },
    },
  }

  local_favouriters = <<~SQL.squish
    ARRAY(SELECT f.account_id FROM favourites f INNER JOIN accounts a ON a.id = f.account_id
      WHERE f.status_id = statuses.id AND a.domain IS NULL) AS local_favouriter_ids
  SQL
  local_bookmarkers = <<~SQL.squish
    ARRAY(SELECT b.account_id FROM bookmarks b INNER JOIN accounts a ON a.id = b.account_id
      WHERE b.status_id = statuses.id AND a.domain IS NULL) AS local_bookmarker_ids
  SQL
  local_poll_voters = <<~SQL.squish
    ARRAY(SELECT a.id FROM accounts a INNER JOIN poll_votes v ON a.id = v.account_id
      WHERE v.poll_id = statuses.poll_id AND a.domain IS NULL GROUP BY a.id) AS local_poll_voter_ids
  SQL
  index_scope ::Status.unscoped.kept.without_reblogs.select('statuses.*', local_bookmarkers, local_favouriters, local_poll_voters)
    .includes(:media_attachments, :local_mentioned, :local_reblogged, :tags, :preloadable_poll, preview_cards_status: :preview_card),
              delete_if: ->(status) { status.searchable_by.empty? }

  root date_detection: false do
    field(:id, type: 'long')
    field(:account_id, type: 'long')
    field(:text, type: 'text', analyzer: 'verbatim', value: ->(status) { status.searchable_text }) { field(:stemmed, type: 'text', analyzer: 'content') }
    field(:tags, type: 'text', analyzer: 'hashtag',  value: ->(status) { status.tags.map(&:display_name) })
    field(:searchable_by, type: 'long', value: ->(status) { status.searchable_by })
    field(:language, type: 'keyword')
    field(:properties, type: 'keyword', value: ->(status) { status.searchable_properties })
    field(:created_at, type: 'date', value: ->(status) { clamp_date(status.created_at) })
  end
end

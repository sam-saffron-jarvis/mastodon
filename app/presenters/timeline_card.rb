# frozen_string_literal: true

# Card rows come from the native attachment query or from a post's JSON
# payload. Share one wire shape; the page supplies its own author renderer.
class TimelineCard
  def self.from_payload(data, link, authors)
    row = data.symbolize_keys
    row[:published_at] = PreviewCard::T.cast(row[:published_at])
    new(row, link['url'], authors[row[:author_account_id]])
  end

  def initialize(row, original_url, author)
    @row = row
    @original_url = original_url
    @author = author
  end

  def render(viewer_id, html)
    row = @row
    result = {
      url: @original_url.presence || row[:url], title: row[:title], description: row[:description],
      language: row[:language], type: PreviewCard::TYPES[row[:type] || 0],
      author_name: row[:author_name], author_url: row[:author_url],
      provider_name: row[:provider_name], provider_url: row[:provider_url],
      html: html.oembed(row[:html]), width: row[:width], height: row[:height],
      image: image_url, image_description: row[:image_description],
      embed_url: row[:embed_url], blurhash: row[:blurhash], published_at: row[:published_at],
    }
    result[:missing_attribution] = row[:unverified_author_account_id] == viewer_id if viewer_id
    result[:authors] = []
    if row[:author_name].present? || row[:author_url].present? || row[:author_account_id]
      result[:authors] << { name: row[:author_name], url: row[:author_url], account: @author && yield(@author) }
    end
    result
  end

  private

  def image_url
    return if @row[:image_file_name].blank?

    NativeTimeline::Assets.attachment_url(collection: :preview_cards, attachment: :image, id: @row[:id],
                                         filename: @row[:image_file_name], storage_schema_version: @row[:image_storage_schema_version],
                                         local: false, format: @row[:image_content_type] == 'image/gif' ? 'jpg' : nil)
  end
end

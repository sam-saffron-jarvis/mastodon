# frozen_string_literal: true

# Keep the authorized root and both walks on their original visibility
# snapshots. The root contributes to viewer flags but isn't in the response.
class NativeStatusContext
  delegate :id, :in_reply_to_id, to: :@root

  def initialize(root)
    @root = root
  end

  def should_fetch_replies?
    FederationReplies::FetchPolicy.due?(local: @root.local || @root.uri.nil?, distributable: [0, 1].include?(@root.visibility),
                                       created_at: @root.created_at, fetched_replies_at: @root.fetched_replies_at)
  end

  def prepare(ancestors, descendants)
    return if ancestors.empty? && descendants.empty?

    @ancestor_count = ancestors.size
    @graph = HomeStatusPage.project([@root, *ancestors, *descendants], render_media: true)
    HomeStatusPage.preload_quote_targets(@graph)
    HomeStatusPage.preload_render_quote_accounts(@graph, render_media: true)
  end

  def json(viewer)
    return { ancestors: [], descendants: [] } unless @graph

    relationships = StatusRelationshipsPresenter.new(@graph, viewer&.account_id, batch_flags: true)
    rendered = @graph.slice(1, @ancestor_count) + @graph.drop(1 + @ancestor_count)
    reads = HomeStatusRenderReads::Page.new
    reads.preload!(rendered, viewer, everyone_role: true)
    page = REST::Timeline.new(viewer, relationships, home_render_media: true, home_render_reads: reads)
    result = { ancestors: page.posts(@graph.slice(1, @ancestor_count)), descendants: page.posts(@graph.drop(1 + @ancestor_count)) }
    ActiveSupport::JSON.encode(result, escape: false)
  end
end

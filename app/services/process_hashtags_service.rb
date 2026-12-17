# frozen_string_literal: true

class ProcessHashtagsService < BaseService
  def call(status, raw_tags = [])
    Posting::Tags.reconcile_scan(status, raw_tags)
  end
end

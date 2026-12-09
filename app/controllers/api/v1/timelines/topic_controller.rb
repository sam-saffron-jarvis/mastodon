# frozen_string_literal: true

class Api::V1::Timelines::TopicController < Api::V1::Timelines::BaseController
  before_action :require_user!, if: :require_auth?

  private

  def require_auth?
    if truthy_param?(:local)
      topic_feed_setting('local') != 'public'
    elsif truthy_param?(:remote)
      topic_feed_setting('remote') != 'public'
    else
      topic_feed_setting('local') != 'public' || topic_feed_setting('remote') != 'public'
    end
  end

  def topic_feed_setting(side)
    Setting["#{side}_topic_feed_access", source: topic_settings_source]
  end

  def topic_settings_source
    Qsql.source
  end
end

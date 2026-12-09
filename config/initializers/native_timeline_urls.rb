# frozen_string_literal: true

ActiveSupport.on_load(:after_routes_loaded) do
  NativeTimeline::Urls.compile!
  NativeTimeline::Assets.compile!
end

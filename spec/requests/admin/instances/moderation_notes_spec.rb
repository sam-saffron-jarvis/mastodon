# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Instance Moderation Notes' do
  describe 'POST /admin/instance/moderation_notes' do
    before { sign_in Fabricate(:admin_user) }

    it 'rejects oversized content even when submitted outside the form' do
      content = 'x' * (InstanceModerationNote::CONTENT_SIZE_LIMIT + 1)

      expect do
        post admin_instance_moderation_notes_path(instance_id: 'mastodon.test'), params: { instance_moderation_note: { content: } }
      end.to not_change(InstanceModerationNote, :count)

      expect(response.body).to include(I18n.t('errors.messages.too_long', count: InstanceModerationNote::CONTENT_SIZE_LIMIT))
    end

    it 'gracefully handles invalid nested params' do
      post admin_instance_moderation_notes_path(instance_id: 'mastodon.test', instance_note: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end

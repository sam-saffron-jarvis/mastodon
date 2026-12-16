# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin warning preset retirement' do
  include_context 'with API authentication', user_fabricator: :admin_user, oauth_scopes: 'admin:write admin:write:accounts'

  let!(:preset) { Fabricate(:account_warning_preset, title: 'Preset', text: 'Preset text', action_category: 'none') }
  let(:target_account) { Fabricate(:account) }

  describe 'canned responses controller' do
    before { sign_in Fabricate(:admin_user) }

    it 'lists the preset value object' do
      get admin_warning_presets_path

      expect(response).to have_http_status(200)
      expect(response.body).to include(preset.text)
    end

    it 'creates, updates and destroys the stored row' do
      expect do
        post admin_warning_presets_path, params: { account_warning_preset: { title: 'New', text: 'New text', action_category: 'silence' } }
      end.to change(AccountWarningPreset, :count).by(1)
      expect(response).to redirect_to(admin_warning_presets_path)

      created = AccountWarningPreset.alphabetic.find { |item| item.text == 'New text' }
      patch admin_warning_preset_path(created), params: { account_warning_preset: { title: 'Updated', text: 'Updated text', action_category: 'suspend' } }
      expect(response).to redirect_to(admin_warning_presets_path)
      expect(AccountWarningPreset.find(created.id)).to have_attributes(title: 'Updated', text: 'Updated text', action_category: 'suspend')

      expect do
        delete admin_warning_preset_path(created)
      end.to change(AccountWarningPreset, :count).by(-1)
      expect(response).to redirect_to(admin_warning_presets_path)
    end

    it 'renders validation errors without writing' do
      expect do
        post admin_warning_presets_path, params: { account_warning_preset: { title: 'Invalid', text: '' } }
      end.to_not change(AccountWarningPreset, :count)

      expect(response).to have_http_status(200)
      expect(response.body).to include(I18n.t('admin.warning_presets.title'))
    end

    it 'keeps the stock record-not-found and permission boundaries' do
      patch admin_warning_preset_path(999_999), params: { account_warning_preset: { text: 'Missing' } }
      expect(response).to have_http_status(404)

      sign_in Fabricate(:moderator_user)
      get admin_warning_presets_path
      expect(response).to have_http_status(403)

      post admin_warning_presets_path, params: { account_warning_preset: { text: 'Denied' } }
      expect(response).to have_http_status(403)
    end
  end

  describe 'moderation action integration' do
    before { sign_in Fabricate(:admin_user) }

    it 'lists presets on the action form and uses the preset text in a warning' do
      get "/admin/accounts/#{target_account.id}/moderation_action/new", params: { type: 'none' }
      expect(response).to have_http_status(200)
      expect(response.body).to include('Preset - Preset text')

      events = capture_notifications('sql.qsql') do
        expect do
          post "/admin/accounts/#{target_account.id}/moderation_action", params: {
            admin_account_action: {
              type: 'none',
              text: 'custom tail',
              send_email_notification: '0',
              warning_preset_id: preset.id,
            },
          }
        end.to change(AccountWarning, :count).by(1)
      end
      expect(events.map { |event| event.payload[:label] }.grep(/\AAccountWarningPresetQueries::/)).to eq(['AccountWarningPresetQueries::Text'])

      expect(response).to redirect_to(admin_account_path(target_account.id))
      expect(AccountWarning.last.text).to eq("Preset text\n\ncustom tail")
    end

    it 'rolls back and returns 404 when the preset is missing' do
      expect do
        post "/admin/accounts/#{target_account.id}/moderation_action", params: {
          admin_account_action: {
            type: 'none',
            text: 'custom tail',
            send_email_notification: '0',
            warning_preset_id: 999_999,
          },
        }
      end.to_not change(AccountWarning, :count)

      expect(response).to have_http_status(404)
    end
  end

  describe 'API account action integration' do
    it 'uses the preset text and returns the stock 404 for a missing preset' do
      post "/api/v1/admin/accounts/#{target_account.id}/action",
           headers: headers,
           params: { type: 'none', text: 'api tail', send_email_notification: false, warning_preset_id: preset.id },
           as: :json

      expect(response).to have_http_status(200)
      expect(AccountWarning.last.text).to eq("Preset text\n\napi tail")

      post "/api/v1/admin/accounts/#{target_account.id}/action",
           headers: headers,
           params: { type: 'none', text: 'api missing', send_email_notification: false, warning_preset_id: 999_999 },
           as: :json

      expect(response).to have_http_status(404)
      expect(response.parsed_body).to eq({ 'error' => 'Record not found' })
    end
  end
end

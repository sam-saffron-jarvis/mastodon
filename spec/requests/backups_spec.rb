# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Backups' do
  include RoutingHelper

  describe 'GET backups#download' do
    let(:user) { Fabricate(:user) }
    let(:backup) { Fabricate(:backup, user: user) }

    before do
      sign_in user
    end

    it 'Downloads a user backup' do
      get download_backup_path(backup)

      expect(response).to redirect_to(backup_dump_url)
    end

    it 'does not expose a backup belonging to another user' do
      foreign_backup = Fabricate(:backup)

      get download_backup_path(foreign_backup)

      expect(response).to have_http_status(:not_found)
      expect(response.headers['Location']).to be_nil
    end

    def backup_dump_url
      full_asset_url(backup.dump.url)
    end
  end
end

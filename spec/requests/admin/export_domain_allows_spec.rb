# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Export Domain Allows' do
  before { sign_in Fabricate(:admin_user) }

  describe 'POST /admin/export_domain_allows/import' do
    it 'gracefully handles invalid nested params' do
      post import_admin_export_domain_allows_path(admin_import: 'invalid')

      expect(response)
        .to redirect_to(admin_instances_path)
    end
  end

  describe 'GET /admin/export_domain_allows/export.csv' do
    before do
      Fabricate(:domain_allow, domain: 'good.domain')
      Fabricate(:domain_allow, domain: 'better.domain')
    end

    it 'returns CSV response with instance domain values' do
      get export_admin_export_domain_allows_path(format: :csv)

      header, *rows = CSV.parse(response.body)

      expect(response)
        .to have_http_status(200)
      expect(header)
        .to eq(['#domain'])
      expect(rows)
        .to contain_exactly(['good.domain'], ['better.domain'])
      expect(response)
        .to have_attachment('domain_allows.csv')
      expect(response.media_type)
        .to eq('text/csv')
    end
  end
end

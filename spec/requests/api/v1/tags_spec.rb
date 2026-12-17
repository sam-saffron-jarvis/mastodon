# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Tags' do
  include_context 'with API authentication', oauth_scopes: 'write:follows'

  describe 'GET /api/v1/tags/:id' do
    subject do
      get "/api/v1/tags/#{name}"
    end

    context 'when the tag exists' do
      let!(:tag) { Fabricate(:tag) }
      let(:name) { tag.name }

      it 'returns the tag', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(response.parsed_body[:name]).to eq(name)
      end
    end

    context 'when the tag does not exist' do
      let(:name) { 'hoge' }

      it 'returns http success' do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the tag name is invalid' do
      let(:name) { 'tag-name' }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST /api/v1/tags/:id/follow' do
    subject do
      post "/api/v1/tags/#{name}/follow", headers: headers
    end

    let!(:tag) { Fabricate(:tag) }
    let(:name) { tag.name }

    it_behaves_like 'forbidden for wrong scope', 'read read:follows'

    context 'when the tag exists' do
      it 'creates follow', :aggregate_failures do
        subject

        expect(response).to have_http_status(:success)
        expect(response.content_type)
          .to start_with('application/json')
        expect(TagFollows.exists?(tag_id: tag.id, account_id: user.account.id)).to be(true)
      end
    end

    context 'when the tag does not exist' do
      let(:name) { 'hoge' }

      it 'creates a new tag with the specified name', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(Tag.find_normalized(name)).to be_present
        expect(TagFollows.exists?(tag_id: Tag.find_by(name: name).id, account_id: user.account.id)).to be(true)
      end
    end

    context 'when the tag name is invalid' do
      let(:name) { 'tag-name' }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the Authorization header is missing' do
      let(:headers) { {} }
      let(:name)    { 'unauthorized' }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST #unfollow' do
    subject do
      post "/api/v1/tags/#{name}/unfollow", headers: headers
    end

    let(:name) { tag.name }
    let!(:tag) { Fabricate(:tag, name: 'foo') }

    before do
      create_tag_follow(account: user.account, tag: tag)
    end

    it_behaves_like 'forbidden for wrong scope', 'read read:follows'

    it 'removes the follow', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(TagFollows.exists?(tag_id: tag.id, account_id: user.account.id)).to be(false)
    end

    context 'when the tag name is invalid' do
      let(:name) { 'tag-name' }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the Authorization header is missing' do
      let(:headers) { {} }
      let(:name)    { 'unauthorized' }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST /api/v1/tags/:id/feature' do
    subject do
      post "/api/v1/tags/#{name}/feature", headers: headers
    end

    let!(:tag) { Fabricate(:tag) }
    let(:name) { tag.name }
    let(:scopes) { 'write:accounts' }

    it_behaves_like 'forbidden for wrong scope', 'read read:follows'

    context 'when the tag exists' do
      it 'creates featured tag', :aggregate_failures do
        subject

        expect(response).to have_http_status(:success)
        expect(response.content_type)
          .to start_with('application/json')
        expect(FeaturedTags.exists?(tag_id: tag.id, account_id: user.account.id)).to be(true)
      end
    end

    context 'when the tag does not exist' do
      let(:name) { 'hoge' }

      it 'creates a new tag with the specified name', :aggregate_failures do
        subject

        expect(response).to have_http_status(200)
        expect(response.content_type)
          .to start_with('application/json')
        expect(Tag.find_normalized(name)).to be_present
        expect(FeaturedTags.exists?(tag_id: Tag.find_by(name: name).id, account_id: user.account.id)).to be(true)
      end
    end

    context 'when the tag name is invalid' do
      let(:name) { 'tag-name' }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the Authorization header is missing' do
      let(:headers) { {} }
      let(:name)    { 'unauthorized' }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end

  describe 'POST #unfeature' do
    subject do
      post "/api/v1/tags/#{name}/unfeature", headers: headers
    end

    let(:name) { tag.name }
    let!(:tag) { Fabricate(:tag, name: 'foo') }
    let(:scopes) { 'write:accounts' }

    before do
      create_featured_tag(account: user.account, tag: tag)
    end

    it_behaves_like 'forbidden for wrong scope', 'read read:follows'

    it 'removes the featured tag', :aggregate_failures do
      subject

      expect(response).to have_http_status(200)
      expect(response.content_type)
        .to start_with('application/json')
      expect(FeaturedTags.exists?(tag_id: tag.id, account_id: user.account.id)).to be(false)
    end

    context 'when the tag name is invalid' do
      let(:name) { 'tag-name' }

      it 'returns http not found' do
        subject

        expect(response).to have_http_status(404)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end

    context 'when the Authorization header is missing' do
      let(:headers) { {} }
      let(:name)    { 'unauthorized' }

      it 'returns http unauthorized' do
        subject

        expect(response).to have_http_status(401)
        expect(response.content_type)
          .to start_with('application/json')
      end
    end
  end
end

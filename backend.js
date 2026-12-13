(() => {
  'use strict';

  const config = window.ARENA_CONFIG || {};
  const configured = Boolean(config.supabaseUrl && config.supabaseAnonKey);
  let client = null;
  let sdkPromise = null;

  async function getClient() {
    if (!configured) throw new Error('Supabase is not configured. Set the project URL and publishable key in backend-config.js.');
    if (!window.supabase || typeof window.supabase.createClient !== 'function') {
      if (!sdkPromise) {
        const loadPromise = new Promise((resolve, reject) => {
          const script = document.createElement('script');
          script.src = 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2';
          script.async = true;
          script.onload = () => {
            if (window.supabase && typeof window.supabase.createClient === 'function') resolve();
            else reject(new Error('The Supabase browser client did not initialize.'));
          };
          script.onerror = () => reject(new Error('The Supabase client could not be loaded. Check your internet connection and reload the page.'));
          document.head.append(script);
        });
        sdkPromise = loadPromise.catch((error) => {
          sdkPromise = null;
          throw error;
        });
      }
      await sdkPromise;
    }
    if (!client) {
      client = window.supabase.createClient(config.supabaseUrl, config.supabaseAnonKey, {
        auth: {
          autoRefreshToken: true,
          detectSessionInUrl: true,
          persistSession: true
        }
      });
    }
    return client;
  }

  async function rows(query) {
    const { data, error } = await query;
    if (error) throw error;
    return data || [];
  }

  async function write(query) {
    const { error } = await query;
    if (error) throw error;
  }

  window.ArenaBackend = Object.freeze({
    configured,
    initialize: async () => {
      if (!configured) return null;
      const supabase = await getClient();
      const { data, error } = await supabase.auth.getSession();
      if (error) throw error;
      return data.session;
    },
    getProfile: async (userId) => {
      const supabase = await getClient();
      const [profile, privateProfile] = await Promise.all([
        supabase
          .from('profiles')
          .select('id, username, display_name, avatar_url, favorite_game, region, bio, rating, wins, public_profile, notifications, arcade_best, created_at')
          .eq('id', userId)
          .single(),
        supabase
          .from('private_profiles')
          .select('role, date_of_birth, player_uid, player_level, mobile_number')
          .eq('id', userId)
          .single()
      ]);
      if (profile.error) throw profile.error;
      if (privateProfile.error) throw privateProfile.error;
      return { ...profile.data, ...privateProfile.data, role: privateProfile.data.role };
    },
    getWorkspaceData: async () => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to load Arena data.');
      const userId = authData.user.id;
      const profile = await window.ArenaBackend.getProfile(userId);
      const [
        profiles, tournaments, tournamentStats, registrations, teams, teamMembers,
        lobbies, lobbyStats, lobbyMembers, matches, transactions, balances,
        announcements, reports, rewards, moderation
      ] = await Promise.all([
        rows(supabase.from('profiles').select('id, username, display_name, avatar_url, favorite_game, region, rating, wins, public_profile').order('rating', { ascending: false })),
        rows(supabase.from('tournaments').select('id, name, game, mode, status, starts_at, capacity, prize_arc, platform, region, format, description, rules, organizer, winner').order('starts_at')),
        rows(supabase.from('tournament_stats').select('tournament_id, players')),
        rows(supabase.from('tournament_registrations').select('id, tournament_id, user_id, team_name, created_at')),
        rows(supabase.from('teams').select('id, name, tag, game, description, created_by, created_at').order('created_at', { ascending: false })),
        rows(supabase.from('team_members').select('team_id, user_id')),
        rows(supabase.from('practice_lobbies').select('id, game, name, mode, map, region, capacity, starts_at, host_id').order('starts_at')),
        rows(supabase.from('practice_lobby_stats').select('lobby_id, players')),
        rows(supabase.from('lobby_members').select('lobby_id, user_id').eq('user_id', userId)),
        rows(supabase.from('matches').select('id, user_id, event, opponent, game, played_at, result, score, status, created_at').order('played_at', { ascending: false })),
        rows(supabase.from('wallet_transactions').select('id, amount, description, source, created_at').eq('user_id', userId).order('created_at', { ascending: false })),
        rows(supabase.from('wallet_balances').select('balance_arc').eq('user_id', userId)),
        rows(supabase.from('announcements').select('id, title, body, published_at').order('published_at', { ascending: false })),
        rows(supabase.from('reports').select('id, user_id, category, target, details, status, created_at').order('created_at', { ascending: false })),
        rows(supabase.from('reward_catalog').select('reward_key, amount_arc')),
        profile.role === 'admin'
          ? rows(supabase.from('user_moderation').select('user_id, muted'))
          : Promise.resolve([])
      ]);

      const profileById = new Map(profiles.map((item) => [item.id, item]));
      profileById.set(userId, profile);
      const tournamentCountById = new Map(tournamentStats.map((item) => [item.tournament_id, item.players]));
      const lobbyCountById = new Map(lobbyStats.map((item) => [item.lobby_id, item.players]));
      const membersByTeam = new Map();
      const memberIdsByTeam = new Map();
      teamMembers.forEach((member) => {
        const members = membersByTeam.get(member.team_id) || [];
        const memberIds = memberIdsByTeam.get(member.team_id) || [];
        const memberProfile = profileById.get(member.user_id);
        members.push(memberProfile ? memberProfile.username || memberProfile.display_name || 'Player' : 'Private player');
        memberIds.push(member.user_id);
        membersByTeam.set(member.team_id, members);
        memberIdsByTeam.set(member.team_id, memberIds);
      });
      const amountByReward = Object.fromEntries(rewards.map((reward) => [reward.reward_key, Number(reward.amount_arc)]));
      const today = new Date().toISOString().slice(0, 10);
      return {
        profile,
        players: profiles.map((item) => ({
          id: item.id,
          username: item.username || item.display_name || 'Player',
          rating: Number(item.rating || 0),
          wins: Number(item.wins || 0),
          game: item.favorite_game || 'Not provided',
          initials: (item.username || item.display_name || 'P').slice(0, 2).toUpperCase(),
          color: '#c9ff57'
        })),
        tournaments: tournaments.map((item) => ({
          id: item.id,
          name: item.name,
          game: item.game,
          mode: item.mode,
          status: item.status,
          start: item.starts_at,
          prize: Number(item.prize_arc),
          players: Number(tournamentCountById.get(item.id) || 0),
          capacity: item.capacity,
          platform: item.platform,
          region: item.region,
          format: item.format,
          description: item.description,
          rules: item.rules,
          organizer: item.organizer,
          winner: item.winner || '',
          monogram: (item.game || 'A').slice(0, 1).toUpperCase()
        })),
        registrations: registrations.map((item) => ({
          id: item.id,
          tournamentId: item.tournament_id,
          userId: item.user_id,
          username: profileById.get(item.user_id)?.username || '',
          teamName: item.team_name,
          date: item.created_at
        })),
        teams: teams.map((item) => ({
          id: item.id,
          name: item.name,
          tag: item.tag,
          game: item.game,
          description: item.description,
          members: membersByTeam.get(item.id) || [],
          memberIds: memberIdsByTeam.get(item.id) || []
        })),
        lobbies: lobbies.map((item) => ({
          id: item.id,
          game: item.game,
          name: item.name,
          mode: item.mode,
          map: item.map,
          region: item.region,
          capacity: item.capacity,
          players: Number(lobbyCountById.get(item.id) || 0),
          host: profileById.get(item.host_id)?.username || profileById.get(item.host_id)?.display_name || 'Private player',
          hostId: item.host_id,
          start: item.starts_at
        })),
        joinedLobbyIds: lobbyMembers.map((item) => item.lobby_id),
        matches: matches.map((item) => ({
          id: item.id,
          userId: item.user_id,
          username: profileById.get(item.user_id)?.username || 'Player',
          event: item.event,
          opponent: item.opponent,
          game: item.game,
          date: item.played_at,
          result: item.result,
          score: item.score,
          status: item.status
        })),
        transactions: transactions.map((item) => ({
          id: item.id,
          amount: Number(item.amount),
          label: item.description,
          kind: item.source,
          date: item.created_at
        })),
        coins: Number(balances[0]?.balance_arc || 0),
        announcements: announcements.map((item) => ({ id: item.id, title: item.title, body: item.body, date: item.published_at })),
        reports: reports.map((item) => ({
          id: item.id,
          userId: item.user_id,
          category: item.category,
          target: item.target,
          details: item.details,
          status: item.status,
          date: item.created_at
        })),
        mutedPlayers: moderation.filter((item) => item.muted).map((item) => item.user_id),
        rewardAmounts: {
          daily: amountByReward['daily-login'] ?? 50,
          profile: amountByReward['profile-ready'] ?? 100,
          community: amountByReward['community-voice'] ?? 25
        },
        claimedRewards: transactions.filter((item) => item.source !== 'daily-login').map((item) => item.source),
        lastDailyReward: transactions.some((item) => item.source === 'daily-login' && item.created_at.slice(0, 10) === today) ? today : '',
        arcadeBest: Number(profile.arcade_best || 0)
      };
    },
    getAdminData: async () => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to view the admin directory.');

      const profile = await window.ArenaBackend.getProfile(authData.user.id);
      if (profile.role !== 'admin') throw new Error('Admin access is required to view the admin directory.');

      const [profiles, privateProfiles, balances, matches, moderation] = await Promise.all([
        supabase
          .from('profiles')
          .select('id, username, display_name, avatar_url, favorite_game, region, bio, rating, wins, public_profile, created_at')
          .order('created_at', { ascending: false }),
        supabase.from('private_profiles').select('id, email, role, mobile_number, date_of_birth, player_uid, player_level, created_at'),
        supabase.from('wallet_balances').select('user_id, balance_arc'),
        supabase
          .from('matches')
          .select('id, user_id, event, opponent, game, played_at, result, score, status, created_at')
          .order('played_at', { ascending: false }),
        supabase.from('user_moderation').select('user_id, muted')
      ]);
      for (const response of [profiles, privateProfiles, balances, matches, moderation]) {
        if (response.error) throw response.error;
      }

      const privateById = new Map(privateProfiles.data.map((profile) => [profile.id, profile]));
      const balanceByUserId = new Map(balances.data.map((balance) => [balance.user_id, balance.balance_arc]));
      const users = profiles.data.map((profile) => {
        const privateProfile = privateById.get(profile.id);
        return {
          ...profile,
          email: privateProfile ? privateProfile.email : '',
          role: privateProfile ? privateProfile.role : 'player',
          mobile_number: privateProfile ? privateProfile.mobile_number : null,
          date_of_birth: privateProfile ? privateProfile.date_of_birth : null,
          player_uid: privateProfile ? privateProfile.player_uid : null,
          player_level: privateProfile ? privateProfile.player_level : null,
          balanceArc: Number(balanceByUserId.get(profile.id) || 0)
        };
      });
      const userById = new Map(users.map((user) => [user.id, user]));
      return {
        users,
        matches: matches.data.map((match) => ({
          ...match,
          username: userById.get(match.user_id)?.username || userById.get(match.user_id)?.display_name || 'Unknown player',
          date: match.played_at
        })),
        mutedPlayers: moderation.data.filter((item) => item.muted).map((item) => item.user_id)
      };
    },
    addAdminMatch: async (match) => {
      const supabase = await getClient();
      const { data: userData, error: userError } = await supabase.auth.getUser();
      if (userError) throw userError;
      if (!userData.user) throw new Error('Sign in as an administrator to add a match.');
      const { error } = await supabase.from('matches').insert({
        user_id: match.userId,
        event: match.event,
        opponent: match.opponent,
        game: match.game,
        played_at: match.playedAt,
        result: match.result,
        score: match.score,
        status: 'verified',
        reviewed_by: userData.user.id,
        reviewed_at: new Date().toISOString()
      });
      if (error) throw error;
    },
    updateProfile: async (profile) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to update your profile.');
      await write(supabase.from('profiles').update({
        username: profile.username,
        display_name: profile.displayName,
        avatar_url: profile.avatar,
        favorite_game: profile.favoriteGame,
        region: profile.region,
        bio: profile.bio,
        public_profile: profile.publicProfile,
        notifications: profile.notifications
      }).eq('id', authData.user.id));
      const privateDetails = {};
      if (profile.dateOfBirth !== undefined) privateDetails.date_of_birth = profile.dateOfBirth;
      if (profile.playerUid !== undefined) privateDetails.player_uid = profile.playerUid;
      if (profile.level !== undefined) privateDetails.player_level = profile.level;
      if (Object.keys(privateDetails).length) {
        await write(supabase.from('private_profiles').update(privateDetails).eq('id', authData.user.id));
      }
    },
    updateArcadeBest: async (score) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to save your aim trainer score.');
      if (!Number.isInteger(score) || score < 0) throw new Error('Aim trainer score must be a non-negative whole number.');
      await write(supabase.from('profiles')
        .update({ arcade_best: score })
        .eq('id', authData.user.id)
        .lt('arcade_best', score));
    },
    createTournament: async (event) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to create a tournament.');
      await write(supabase.from('tournaments').insert({
        name: event.name,
        game: event.game,
        mode: event.mode,
        status: event.status || 'upcoming',
        starts_at: event.start,
        capacity: event.capacity,
        prize_arc: event.prize,
        platform: event.platform,
        region: event.region,
        format: event.format,
        description: event.description,
        rules: event.rules,
        organizer: event.organizer || 'Arena Community',
        created_by: authData.user.id
      }));
    },
    updateTournament: async (id, event) => {
      const supabase = await getClient();
      await write(supabase.from('tournaments').update({
        name: event.name,
        game: event.game,
        mode: event.mode,
        status: event.status,
        starts_at: event.start,
        capacity: event.capacity,
        prize_arc: event.prize,
        platform: event.platform,
        region: event.region,
        format: event.format,
        description: event.description,
        rules: event.rules,
        winner: event.winner || null
      }).eq('id', id));
    },
    registerForTournament: async (id, teamName) => {
      const supabase = await getClient();
      const { error } = await supabase.rpc('register_for_tournament', {
        p_tournament_id: id,
        p_team_name: teamName || ''
      });
      if (error) throw error;
    },
    createTeam: async (team) => {
      const supabase = await getClient();
      const { error } = await supabase.rpc('create_arena_team', {
        p_name: team.name,
        p_tag: team.tag,
        p_game: team.game,
        p_description: team.description || ''
      });
      if (error) throw error;
    },
    joinTeam: async (id) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to join a team.');
      await write(supabase.from('team_members').insert({ team_id: id, user_id: authData.user.id }));
    },
    leaveTeam: async (id) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to leave a team.');
      await write(supabase.from('team_members').delete().eq('team_id', id).eq('user_id', authData.user.id));
    },
    createLobby: async (lobby) => {
      const supabase = await getClient();
      const { error } = await supabase.rpc('create_practice_lobby', {
        p_game: lobby.game,
        p_name: lobby.name,
        p_mode: lobby.mode,
        p_map: lobby.map,
        p_region: lobby.region,
        p_capacity: lobby.capacity,
        p_starts_at: lobby.start
      });
      if (error) throw error;
    },
    updateLobby: async (id, lobby) => {
      const supabase = await getClient();
      await write(supabase.from('practice_lobbies').update({
        game: lobby.game,
        name: lobby.name,
        mode: lobby.mode,
        map: lobby.map,
        region: lobby.region,
        capacity: lobby.capacity,
        starts_at: lobby.start
      }).eq('id', id));
    },
    deleteLobby: async (id) => {
      const supabase = await getClient();
      await write(supabase.from('practice_lobbies').delete().eq('id', id));
    },
    joinLobby: async (id) => {
      const supabase = await getClient();
      const { error } = await supabase.rpc('join_practice_lobby', { p_lobby_id: id });
      if (error) throw error;
    },
    leaveLobby: async (id) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to leave a practice lobby.');
      await write(supabase.from('lobby_members').delete().eq('lobby_id', id).eq('user_id', authData.user.id));
    },
    claimReward: async (key) => {
      const supabase = await getClient();
      const { error } = await supabase.rpc('claim_arena_reward', { p_reward_key: key });
      if (error) throw error;
    },
    updateRewardSettings: async (amounts) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to update rewards.');
      await write(supabase.from('reward_catalog').upsert([
        { reward_key: 'daily-login', amount_arc: amounts.daily, updated_by: authData.user.id },
        { reward_key: 'profile-ready', amount_arc: amounts.profile, updated_by: authData.user.id },
        { reward_key: 'community-voice', amount_arc: amounts.community, updated_by: authData.user.id }
      ], { onConflict: 'reward_key' }));
    },
    createAnnouncement: async (announcement) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to publish announcements.');
      await write(supabase.from('announcements').insert({
        title: announcement.title,
        body: announcement.body,
        created_by: authData.user.id
      }));
    },
    deleteAnnouncement: async (id) => {
      const supabase = await getClient();
      await write(supabase.from('announcements').delete().eq('id', id));
    },
    createReport: async (report) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in to report an issue.');
      await write(supabase.from('reports').insert({
        user_id: authData.user.id,
        category: report.category,
        target: report.target,
        details: report.details,
        status: 'open'
      }));
    },
    resolveReport: async (id) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to resolve reports.');
      await write(supabase.from('reports').update({
        status: 'resolved',
        resolved_by: authData.user.id,
        resolved_at: new Date().toISOString()
      }).eq('id', id));
    },
    setPlayerModeration: async (id, muted) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to update moderation.');
      await write(supabase.from('user_moderation').upsert({
        user_id: id,
        muted,
        updated_by: authData.user.id
      }, { onConflict: 'user_id' }));
    },
    verifyMatch: async (id) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user) throw new Error('Sign in as an administrator to verify matches.');
      await write(supabase.from('matches').update({
        status: 'verified',
        reviewed_by: authData.user.id,
        reviewed_at: new Date().toISOString()
      }).eq('id', id));
    },
    signInWithPassword: async (email, password) => {
      const supabase = await getClient();
      const identifier = email.trim();
      const credentials = identifier.startsWith('+')
        ? { phone: identifier, password }
        : { email: identifier.toLowerCase(), password };
      const { error } = await supabase.auth.signInWithPassword(credentials);
      if (error) throw error;
    },
    sendSignupOtp: async (phone) => {
      const supabase = await getClient();
      const { error } = await supabase.auth.signInWithOtp({
        phone,
        options: { shouldCreateUser: true }
      });
      if (error) throw error;
    },
    verifySignupOtp: async (phone, token) => {
      const supabase = await getClient();
      const { data, error } = await supabase.auth.verifyOtp({ phone, token, type: 'sms' });
      if (error) throw error;
      if (!data.user || !data.session || !data.user.phone_confirmed_at) {
        throw new Error('The mobile number could not be confirmed. Request a new code and try again.');
      }
      if (data.user.email || data.user.user_metadata?.arena_signup_complete) {
        await supabase.auth.signOut();
        throw new Error('An Arena account already uses this mobile number. Sign in instead.');
      }
      return data.user;
    },
    completePhoneSignup: async (details) => {
      const supabase = await getClient();
      const { data: authData, error: authError } = await supabase.auth.getUser();
      if (authError) throw authError;
      if (!authData.user || !authData.user.phone_confirmed_at) {
        throw new Error('Verify your mobile number before completing signup.');
      }
      if (authData.user.user_metadata?.arena_signup_complete) {
        throw new Error('This mobile number already has an Arena account. Sign in instead.');
      }
      const { error: updateError } = await supabase.auth.updateUser({
        email: details.email,
        password: details.password
      });
      if (updateError) throw updateError;
      await write(supabase.from('profiles').update({
        username: details.username,
        display_name: details.displayName,
        favorite_game: details.game
      }).eq('id', authData.user.id));
      await write(supabase.from('private_profiles').update({
        date_of_birth: details.dateOfBirth,
        player_uid: details.playerUid,
        player_level: details.level
      }).eq('id', authData.user.id));
      const { error: metadataError } = await supabase.auth.updateUser({
        data: { ...authData.user.user_metadata, arena_signup_complete: true }
      });
      if (metadataError) throw metadataError;
    },
    signOut: async () => {
      const supabase = await getClient();
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    },
    onAuthStateChange: (callback) => {
      if (!client) throw new Error('Initialize Supabase before subscribing to authentication changes.');
      return client.auth.onAuthStateChange(callback);
    }
  });
})();

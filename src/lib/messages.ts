// Every message the app shows players about signups, characters and their
// profile, in one place so the wording can be read and changed without
// hunting through the code. Plain module: safe to import from server and
// client code alike.
//
// The DB_* tables are keyed by the codes the database functions raise
// (claim_seat, join_waitlist, cancel_signup, set_character_active...). Those codes are stable,
// so if admins ever need to edit this text without a deploy, these tables map
// directly onto a `messages (code, text)` table.
//
// Messages that include a value (a campaign name, a time) are functions.

// ---- Database refusal codes ---------------------------------------------------

// claim_seat(): signing up for a session.
export const DB_CLAIM: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  SESSION_NOT_FOUND: "This session isn't open for signups.",
  SESSION_NOT_OPEN: "This session isn't open for signups.",
  SIGNUPS_NOT_OPEN_YET: "Signup for this session hasn't opened yet.",
  SESSION_STARTED: "This session has already started.",
  // Banned from this campaign or everywhere. Neutral on purpose (owner decision).
  SIGNUP_UNAVAILABLE: "Unable to sign up, please contact an admin.",
  CHARACTER_INVALID: "That character isn't one of your active characters.",
  CHARACTER_BLOCKED: "A DM blocked that character, so it can't sign up. Contact the DM.",
  CHARACTER_WRONG_CAMPAIGN:
    "That character plays in a different campaign. Pick one from this session's campaign.",
  CAMPAIGN_NOT_OPEN: "This campaign isn't taking signups right now.",
  ALREADY_SIGNED_UP: "You're already signed up for this session.",
  OVERLAPPING_SEAT:
    "You already have a seat in another session at the same time. Cancel that one first.",
  SESSION_FULL: "Sorry, this session is full. Someone took the last seat.",
  SEAT_HELD: "The open seat is being held for someone on the waitlist.",
  OFFER_EXPIRED: "Your time to take this seat ran out, and it has gone to another player.",
  TOO_MANY_NOTES:
    "You've sent this DM several notes in the last hour. Leave the note empty, or try again later.",
};

// join_waitlist(): waiting for a seat in a full session. Shares claim_seat()'s
// checks, so it shares their messages.
export const DB_JOIN_WAITLIST: Record<string, string> = {
  ...DB_CLAIM,
  ALREADY_ON_WAITLIST: "You're already on this waitlist.",
  SEATS_AVAILABLE: "A seat just opened, so you can sign up instead of waiting.",
};

// leave_waitlist(): never gives up a confirmed seat.
export const DB_LEAVE_WAITLIST: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  NOT_ON_WAITLIST: "You're not on this waitlist any more.",
  SESSION_STARTED: "This session has already started.",
};

// cancel_signup(): cancelling your own signup.
export const DB_CANCEL: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  SIGNUP_NOT_FOUND: "That signup wasn't found.",
  SESSION_STARTED: "This session has started, so the signup can't be cancelled.",
  ALREADY_CANCELLED: "That signup was already cancelled.",
  TOO_MANY_NOTES:
    "You've sent this DM several notes in the last hour. Leave the note empty, or try again later.",
};

// switch_seat(): moving a confirmed seat to an overlapping session. Any
// claim_seat() refusal can come back too; it means the old seat was kept.
export const DB_SWITCH: Record<string, string> = {
  ...DB_CLAIM,
  SWITCH_FROM_INVALID: "Your other seat has changed. Check your seats, then try again.",
  SWITCH_SAME_SESSION: "You're already signed up for this session.",
  NOT_OVERLAPPING: "Your other seat isn't at the same time any more, so you can sign up here without switching.",
  SESSION_STARTED: "One of the two sessions has already started, so you can't switch. You kept your seat.",
  SESSION_FULL: "Sorry, this session filled up. You kept your other seat.",
  SEAT_HELD: "The open seat is being held for someone on the waitlist. You kept your other seat.",
  OFFER_EXPIRED:
    "Your time to take this seat ran out, and it has gone to another player. You kept your other seat.",
};

// set_character_active(): activating or deactivating a character.
export const DB_SET_ACTIVE: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  CHARACTER_BLOCKED: "A DM blocked this character, so it can't be reactivated. Contact the DM.",
  NOT_ALLOWED: "Couldn't change it: character not found.",
  CHARACTER_NOT_FOUND: "Couldn't change it: character not found.",
};

// save_character(): name, species and classes in one go.
export const DB_SAVE_CHARACTER: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  CHARACTER_NOT_FOUND: "Couldn't save: character not found.",
  NAME_LENGTH: "Enter a character name of 1 to 64 characters.",
  SPECIES_LENGTH: "Species can be at most 64 characters.",
  NAME_TAKEN: "You already have a character with that name there.",
  CLASS_INVALID: "Give each class a name and a level from 1 to 20, or remove it.",
  CLASS_TWICE: "You entered the same class twice. Put its levels together.",
  TOTAL_LEVEL_OVER_20: "The total level can be at most 20.",
};

// move_character() on the player's own profile.
export const DB_MOVE: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  CHARACTER_NOT_FOUND: "Couldn't move it: character not found.",
  NOT_ALLOWED: "Couldn't move it: character not found.",
  CHARACTER_BLOCKED: "A DM blocked this character, so it can't move. Contact the DM.",
  CHARACTER_HAS_SIGNUPS: "This character has already signed up for a session, so it can't move. You can copy it instead.",
  SAME_CAMPAIGN: "The character is already there. Reload the page.",
  CAMPAIGN_NOT_OPEN: "That campaign isn't taking signups right now.",
  NAME_TAKEN: "You already have a character with that name there. Rename one of them first.",
};

// move_character() by a DM or admin, on the campaign's manage page.
export const DB_MOVE_FOR_PLAYER: Record<string, string> = {
  ...DB_MOVE,
  CHARACTER_NOT_FOUND: "That character no longer exists. Reload the page.",
  NOT_ALLOWED: "You can only move characters in campaigns you run.",
  CHARACTER_BLOCKED: "This character is blocked. Unblock it first, on the Bans tab.",
  CHARACTER_HAS_SIGNUPS: "This character has already signed up for a session, so it can't move.",
  NAME_TAKEN: "The player already has a character with that name in that campaign.",
};

export const DB_COPY: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  CHARACTER_NOT_FOUND: "Couldn't copy it: character not found.",
  CHARACTER_BLOCKED: "A DM blocked this character, so it can't be copied. Contact the DM.",
  CAMPAIGN_NOT_OPEN: "That campaign isn't taking signups right now.",
  NAME_TAKEN: "You already have a character with that name there. Pick another name.",
  NAME_LENGTH: "Enter a character name of 1 to 64 characters.",
};

// The functions raise their code as the whole message, e.g. "SESSION_FULL".
// Unknown errors keep the raw text after a short lead-in, so nothing is hidden.
export function dbMessage(table: Record<string, string>, raw: string, fallback: string): string {
  return table[raw.trim()] ?? `${fallback}: ${raw}`;
}

// ---- Session board: signup and cancel -----------------------------------------

export const SIGNUP = {
  missingSession: "Missing session.",
  pickCharacter: "Pick a character.",
  missingSignup: "Missing signup.",
  noteTooLong: (max: number) => `The note to the DM can be at most ${max} characters.`,
  oldNoteUnavailable:
    "Notes to the DM you're leaving aren't available on this site yet. Clear that box to switch.",
  cancelNoteUnavailable:
    "Notes to the DM when cancelling aren't available on this site yet. Clear the box to cancel.",
  claimFailed: "Couldn't sign up",
  cancelFailed: "Couldn't cancel",
  claimed: "You're in. Your seat is confirmed.",
  switchFailed: "Couldn't switch",
  switched: (from: string) => `Switched. You're in here, and your seat in "${from}" is free for someone else.`,
  missingFrom: "Missing your other seat. Reload the page and try again.",
  cancelled: "Cancelled. Your seat is free for someone else.",
  joinFailed: "Couldn't join the waitlist",
  joined: "You joined the waitlist.",
  leaveFailed: "Couldn't leave the waitlist",
  left: "You left the waitlist.",
};

// Why a card shows no Sign up button. Mirrors claim_seat's rules; the
// database still has the final say (DB_CLAIM).
export const BOARD_NOTICE = {
  started: "This session has started.",
  campaignClosed: (campaign: string) => `${campaign} isn't taking signups right now.`,
  // The time for this player. Never says that others can sign up sooner (owner
  // decision, 2027-01-01).
  opensAt: (when: string) => `Signup opens on ${when}.`,
  full: "This session is full.",
  // Above "Join the waitlist".
  waitlistIntro: (held: boolean) =>
    held
      ? "The open seat is being held for someone on the waitlist. You can wait for a seat too."
      : "This session is full. You can wait for a seat.",
  // offersLive is false on a database that doesn't have timed offers yet.
  waitlistHow: (offersLive: boolean) =>
    offersLive
      ? "When a seat opens, it's held for the first person in line, who gets a Discord message " +
        "with a deadline. On your profile page you can test that messages reach you, and choose to " +
        "be seated automatically when you're next in line."
      : "The app doesn't message you about open seats yet. If one opens, whoever takes it first " +
        "gets it, so check back here.",
  offer: (deadline: string) => `A seat is held for you until ${deadline}.`,
  offerLapse:
    "If you don't answer by then, it goes to the next person and you move to the bottom of the waitlist.",
  // For the only person waiting.
  offerLapseAlone: "If you don't answer by then, the seat opens to anyone.",
  declineConfirm: "Turn down this seat and leave the waitlist? The seat goes to the next person.",
  waitlistOverlap: (otherTitle: string) =>
    `You keep your seat in "${otherTitle}" (same time) while you wait.`,
  waitlistOpen: "A seat is open. Take it before someone else does.",
  leaveConfirm: "Leave the waitlist? If you join again, you start at the bottom.",
  overlap: (otherTitle: string) =>
    `You already have a seat in "${otherTitle}" at the same time, and it has started.`,
  // Shown above "Switch to this session" when the player holds an
  // overlapping seat that can still be given up.
  switchIntro: (otherTitle: string, table: string) =>
    `You're signed up for "${otherTitle}" (${table}) at the same time. Switching gives up that seat.`,
  switchConfirm: (otherTitle: string) =>
    `Give up your seat in "${otherTitle}" and take this one? If this session fills first, you keep your old seat.`,
  noCharacter: (campaign: string) => `You need an active character in ${campaign} to sign up.`,
  noCharacterWait: (campaign: string) =>
    `You need an active character in ${campaign} to join the waitlist.`,
};

// The page for one session (/sessions/<id>) when it can't be shown.
export const SESSION_PAGE = {
  goneTitle: "Session not available",
  gone: "This session is over, or it was taken off the board.",
};

// ---- Manage > Status (admins) ----------------------------------------------------

// The names of the problems come from the database (private.find_problems()),
// because the Discord alerts use the same ones.
export const STATUS = {
  allGood: "Everything is working.",
  now: "Not working now",
  over: "Fixed in the last 7 days",
  since: (when: string) => `Since ${when}`,
  justNow: "Noticed just now",
  from: (start: string, end: string) => `${start} to ${end}`,
  unreachable: "Players the bot can't message",
  unreachableHint: "Only they can fix this. They can check it with the test message on their profile.",
  // By discord_messages.last_error.
  reasons: {
    discord_50278: "Not in the Discord server",
    discord_50007: "Doesn't allow direct messages, or blocked the bot",
    discord_10013: "Discord account not found",
    no_discord_id: "No Discord account linked",
  } as Record<string, string>,
  adminsOnly: "Only admins can see this page.",
  unavailable: "The status page isn't available on this site yet.",
};

// ---- Error pages: a wrong link, or something broke ------------------------------

// The title is the owner's wording. The details never include the technical
// error: that goes to the server log, under the reference shown to the visitor.
export const ERROR_PAGE = {
  title: "Ouch, looks like I took an arrow to the knee!",
  notFound: "This page doesn't exist. The link may be wrong or out of date.",
  broken:
    "Something went wrong. If you were signing up or saving something, check whether it went " +
    "through before you do it again.",
  reference: (code: string) => `If it keeps happening, tell an admin and give them this code: ${code}`,
  retry: "Try again",
  home: "Back to the sessions",
};

// ---- Profile: display name and characters -------------------------------------

export const PROFILE = {
  signOutFailed: "Couldn't sign you out, so you're still signed in. Try again.",
  signedOut: "You're signed out. Sign in again.",
  nameLength: (max: number) => `Enter a name of 1 to ${max} characters.`,
  characterNameLength: (max: number) => `Enter a character name of 1 to ${max} characters.`,
  speciesTooLong: (max: number) => `Species can be at most ${max} characters.`,
  pickCampaign: "Pick the campaign this character plays in.",
  duplicateName: (name: string) => `You already have a character named "${name}" there.`,
  campaignGone: "That campaign no longer exists.",
  campaignNotOpen: "That campaign isn't taking signups right now. Pick another one.",
  missingCharacter: "Missing character.",
  saveFailed: "Couldn't save",
  profileMissing: "Couldn't save: profile not found.",
  addFailed: "Couldn't add the character",
  classesUnavailable: "Classes can't be saved on this site yet.",
  totalTooHigh: (max: number) => `It can be at most ${max}.`,
  changeFailed: "Couldn't change it",
  saved: "Saved.",
  pickTimeFormat: "Pick 12-hour or 24-hour.",
  added: (name: string) => `Added ${name}.`,
  activated: "Activated.",
  deactivated: "Deactivated.",
  noCampaign: "No campaign yet",
  campaignHint: "A character needs a campaign before it can sign up.",
  moveFailed: "Couldn't move it",
  moved: "Moved.",
  copyFailed: "Couldn't copy it",
  copied: (name: string) => `Added ${name}.`,
  // Shown on a DM-blocked character in the list.
  blockedActive: "Blocked by the DM: this character can't be used to sign up.",
  blockedInactive: "This character was blocked by the DM and can't be reactivated.",
  blockedHelp:
    "Contact the DM, or create a new character for another campaign. If you're reusing " +
    "this character in another campaign, create it there with the same name.",
};

// ---- Profile: Discord messages --------------------------------------------------

// send_test_discord_message(): the "Send me a test message" button.
export const DB_TEST_MESSAGE: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  NO_DISCORD_ID: "Your profile has no Discord account linked. Sign out and sign in again.",
  TEST_TOO_SOON: "You just sent a test. Wait a few minutes before sending another.",
};

// The two switches that turn Discord messages off, on the profile page.
export const MESSAGE_SETTINGS = {
  openings: "Tell me when I can sign up for a game, or when signup opens for a game I run",
  openingsHint: "You may also get one reminder if you haven't signed up.",
  seats: "Tell me about my seats and waitlist offers",
  seatsHint:
    "Careful: a waitlist offer only lasts a few hours. With this off, you could be offered a seat " +
    "and lose it, or be seated automatically, without a message. You're still told if the DM " +
    "lowers the number of seats and you lose yours.",
  signups: "Confirm it when I sign up or join a waitlist",
  games: "Remind me on the day of my game",
  reminders: "Tell me who has signed up, 90 minutes before a session I run",
  remindersHint:
    "After that, you also get a message each time a player takes or gives up a seat, until the " +
    "session starts. These are sent at any hour.",
  attendance: "Remind me when attendance isn't marked for a game",
  attendanceHint: "One and two weeks after a game you ran. Admins hear about any game after three weeks.",
  newUsers: "Tell me when someone new joins the app",
  newUsersHint: "New users are listed under Messages either way.",
  problems: "Tell me when something in the app isn't working",
  problemsHint: "Problems are listed under Manage, Status either way.",
};

// The two waitlist settings on the profile page.
export const WAITLIST_SETTINGS = {
  autoSeat: "Seat me automatically when I'm next in line",
  autoSeatHint:
    "You get a message and can cancel, on game day too. If you have a seat at another table at " +
    "that time, you're asked first and never moved.",
  overnight: "Message me between 10 PM and 9 AM too",
  overnightHint:
    "Otherwise messages about signup and waitlists wait until 9 AM, except for games that start " +
    "by 10 AM. The time you have to answer a waitlist offer doesn't run overnight either way.",
};

const CANT_REACH =
  "The app can't message you on Discord. Check that you're in the group's Discord server, " +
  "that you allow direct messages from its members, and that you haven't blocked the bot. " +
  "Then send another test.";

export const DISCORD_MESSAGES = {
  unavailable: "The app doesn't send Discord messages yet.",
  // Always shown, at the top of My notifications (owner, 2027-01-01).
  keepUnblocked:
    "Please don't block the app's bot on Discord, or you could miss important notifications.\n" +
    "Use the settings below to control/limit messaging.",
  intro:
    "When you're on a waitlist and a seat opens for you, the app messages you on Discord. " +
    "Send a test now to check that messages reach you.",
  queued: "On its way. It should arrive within a couple of minutes.",
  sendFailed: "Couldn't send the test",
  // Result of the latest test, by discord_messages.state.
  waiting: "Your last test is still on its way. Reload this page to check again.",
  sent: "Your last test message was delivered.",
  notSent: "Your last test couldn't be sent. This is a problem with the app, not with your settings.",
  cantReach: CANT_REACH,
};

// Discord's codes for "this person can't be reached" (the sender stores them
// as last_error). Anything else is a problem on our side.
export const DISCORD_UNREACHABLE = ["discord_10013", "discord_50007", "discord_50278"];

// ---- DM/admin pages: campaigns -------------------------------------------------

export const MANAGE = {
  signedOut: "You're signed out. Sign in again.",
  notDm: "Only DMs and admins can manage campaigns.",
  notYours: "You don't manage this campaign, so you can't change it.",
  nameLength: (max: number) => `Enter a campaign name of 1 to ${max} characters.`,
  duplicateName: (name: string) => `There's already a campaign named "${name}".`,
  pickType: "Pick a campaign type.",
  pickStatus: "Pick a status.",
  badOption: "One of the choices (type, status or table) no longer exists. Reload the page and pick again.",
  openPair: (which: string) =>
    `For ${which} signups, fill in both the number of days and the time, or leave both empty.`,
  openDays: (max: number) => `Days before must be a whole number from 0 to ${max}.`,
  badTime: "Enter the time as hours and minutes, for example 10:01.",
  priorityAfterGeneral: "Priority signups must open before (or when) general signups open.",
  levelRange: "Levels must be whole numbers from 1 to 20, or left empty.",
  levelOrder: "The lowest starting level can't be above the highest.",
  descriptionTooLong: (max: number) => `The description can be at most ${max} characters.`,
  createFailed: "Couldn't create the campaign",
  saveFailed: "Couldn't save the campaign",
  saved: "Saved.",
};

// ---- DM/admin pages: sessions --------------------------------------------------

// Codes the database raises when a session is saved.
export const DB_SESSION: Record<string, string> = {
  CAP_BELOW_CONFIRMED:
    "More players are already confirmed than that seat cap allows. Raise the cap, or ask " +
    "players to cancel first.",
  DM_NOT_ELIGIBLE: "That person isn't a DM, so they can't run a session. Pick someone else.",
  NO_VALID_DM:
    "This session has nobody to run it, so it can't be published. Pick a DM for this session, or add " +
    "a DM to the campaign first.",
  SESSION_HAS_PLAYERS:
    "Players are signed up or on the waitlist, so this session can't go back to draft: they would " +
    "keep a place they can no longer see. If it can't go ahead as planned, set it to Cancelled " +
    "instead. The campaign's DMs can then create a new session with the same details from this page.",
  SESSION_ENDED:
    "This session has ended, so it can't move to a new date: its players, attendance and recap would " +
    "come along. The campaign's DMs can create a new session with the same details from this page.",
  DATE_PASSED:
    "That date and time have passed, and players are signed up. Pick a future date, or cancel the " +
    "session if it isn't happening.",
  OPEN_TIME_AFTER_START:
    "The usual signup time falls after this session starts. Set the signup open times for " +
    "this session yourself.",
  PRIORITY_AFTER_GENERAL:
    "Regulars would be able to sign up later than everyone else. Set a time for everyone too, " +
    "or an earlier one for regulars.",
};

// Lowering the seat cap below the signups (preview_lower_seat_cap(), lower_seat_cap()).
export const DB_LOWER_CAP: Record<string, string> = {
  NOT_ALLOWED: "You don't manage this session, so you can't change it.",
  SESSION_NOT_FOUND: "This session no longer exists.",
  SESSION_NOT_OPEN: "Players can only be moved to the waitlist while the session is published.",
  SESSION_STARTED: "The session has started, so players can't be moved to the waitlist any more.",
  CAP_TOO_LATE:
    "More players are signed up than that seat cap allows. In the last hour before the session, " +
    "players can't be moved to the waitlist any more.",
  CAP_INVALID: "The seat cap has changed. Reload the page and try again.",
};

export const LOWER_CAP = {
  title: (cap: number, moving: number) =>
    `With ${cap} ${cap === 1 ? "seat" : "seats"}, ${moving === 1 ? "1 player loses their" : `${moving} players lose their`} seat`,
  explain: (n: number) =>
    n === 1
      ? "They move to the front of the waitlist and get a Discord message about it."
      : "They move to the front of the waitlist, in this order, and get a Discord message about it.",
  nothingYet: "Nothing has been saved yet.",
  restSaved: "Your other changes are saved.",
  confirm: (n: number) => (n === 1 ? "Save and move this player" : `Save and move these ${n} players`),
  keep: "Go back",
  changed: "The signups changed in the meantime, so nobody was moved. Check the new list.",
  changedFits: "The signups changed in the meantime, and everyone fits now. Save again to lower the seat cap.",
  done: (n: number) => `Saved. ${n === 1 ? "1 player was" : `${n} players were`} moved to the waitlist.`,
  previewFailed: "Couldn't check who would lose their seat",
  // The rest of the form is saved before the cap.
  failed: "Your other changes were saved, but the seat cap wasn't",
};

// A new time that puts players in two games at once (preview_session_clashes()).
export const CLASH = {
  title: "This time overlaps with another session",
  explain: (names: string[]) =>
    `Signed up for both: ${names.join(", ")}.`,
  what: "If you go ahead, they keep both seats and get a Discord message asking them to cancel one.",
  confirm: "Save anyway",
  changed: "The signups changed in the meantime, so nothing was saved. Check the new list.",
  previewFailed: "Couldn't check for overlapping sessions",
};

// A session someone ran before leaving the campaign.
export const PAST_SESSION = {
  readOnly: "You ran this session, but you're no longer a DM of this campaign, so you can read it but not change it.",
  noPlayers: "Nobody had a seat.",
  noNotes: "No notes.",
  noRecap: "No recap was written.",
};

export const SESSION_FORM = {
  signedOut: "You're signed out. Sign in again.",
  notYours: "You don't manage this session, so you can't change it.",
  notYourCampaign: "You can only add sessions to campaigns you run.",
  titleLength: (max: number) => `The title can be at most ${max} characters.`,
  pickDate: "Pick the session's date.",
  pickTimes: "Enter a start and an end time.",
  quarterHours: "Start and end times must be on the quarter hour (:00, :15, :30 or :45).",
  pickTable: "Pick a table.",
  badCap: "The seat cap must be a whole number from 1 to 50.",
  levelRange: "Levels must be whole numbers from 1 to 20, or left empty.",
  levelOrder: "The lowest level can't be above the highest.",
  descriptionTooLong: (max: number) => `The description can be at most ${max} characters.`,
  badStatus: "Pick a status.",
  badOpenTime: "Enter the signup open time as a date and time, or leave it empty.",
  openAfterStart: "Signups must open before the session starts.",
  priorityAfterGeneral: "Priority signups must open before (or when) general signups open.",
  tableBooked: "That table already has another session at an overlapping time.",
  badOption: "One of the choices (table or DM) no longer exists. Reload the page and pick again.",
  createFailed: "Couldn't create the session",
  saveFailed: "Couldn't save the session",
  saved: "Saved.",
  // Someone else (or the same DM on another device) saved it in the meantime.
  changed:
    "This session was changed after you opened this page, so nothing was saved. Reload the page to " +
    "see how it is now, then make your change again.",
  cancelledMeanwhile:
    "This session was cancelled after you opened this page, so nothing was saved. Reload the page to " +
    "see how it is now.",
  // On a session's page when players have a seat.
  playersTold: (n: number) =>
    `${n} player${n === 1 ? " is" : "s are"} signed up. If you change the time or venue, or cancel, everyone with a ` +
    "seat or a waitlist place automatically gets a Discord message.",
  // The same on a database without those messages (20261230030000).
  playersNotTold: (n: number) =>
    `${n} player${n === 1 ? " is" : "s are"} signed up. They aren't notified of changes yet, so tell them in ` +
    "Discord if you change the time or cancel.",
  reload: "Reload the page",
  formerDm: (name: string | null) => (name ? `${name} (no longer a DM)` : "Someone who is no longer a DM"),
  // The page of a cancelled or ended session, and the new session made from it.
  copyHint: "This session is cancelled. You can create a new one with the same details.",
  copyHintEnded:
    "This session has ended. To play again, create a new one with the same details. Players, attendance and " +
    "the recap aren't copied.",
  copyButton: "New session with these details",
  copied: (title: string, datePassed: boolean) =>
    `The details are copied from the session "${title}". ` +
    (datePassed ? "Its date has passed, so pick a new one. " : "Change what you need. ") +
    "Players, attendance and the recap aren't copied: players sign up again.",
  // Above the title, when the copied session had its own name.
  renameCopy: (title: string) => `Copied from "${title}". Give this session its own name if you can.`,
};

// ---- DM/admin pages: attendance and the regulars rule ------------------------------

// save_attendance()
export const DB_ATTENDANCE: Record<string, string> = {
  NOT_ALLOWED: "You don't manage this session, so you can't change it.",
  SESSION_NOT_FOUND: "This session no longer exists.",
  SESSION_NOT_PUBLISHED: "Only a published session has attendance. This one is a draft or was cancelled.",
  SESSION_NOT_STARTED: "You can enter attendance once the session has started.",
  ATTENDANCE_INCOMPLETE: "Mark everyone who had a seat before saving.",
  ATTENDANCE_CONFLICT: "Someone is marked both ways. Reload the page and try again.",
  ATTENDANCE_NOT_IN_CAMPAIGN: "Someone you added has no character in this campaign.",
  ATTENDANCE_BAD_GUESTS: "The number of people who aren't on the site must be a whole number from 0 to 50.",
};

// Top of every page, except on production.
export const TEST_SITE = "Test site: nothing here is a real signup";

export const ATTENDANCE = {
  hint:
    "Signing up doesn't count as coming, so mark each person. If someone left early, you decide " +
    "whether it counts. You can correct this later. It isn't shown on the public pages.",
  nobodyListed: "Nobody had a seat.",
  newPlayer:
    "Someone brand new? Have them sign in and add a character in this campaign. Then reload this page to add them.",
  guests: "People who came but aren't on the site",
  guestsHint:
    "Just how many. If one of them joins later and adds a character in this campaign, you can add " +
    "them here by name.",
  left: (n: number) => `${n} still to mark.`,
  saveFailed: "Couldn't save attendance",
  saved: "Attendance saved.",
  savedNobody: "Attendance saved with nobody there. A day nobody came to doesn't count toward who is a regular.",
  savedGuestsOnly:
    "Attendance saved. A day when nobody from the site came doesn't count toward who is a regular.",
  didntHappen: "This game didn't happen",
  didntHappenQuestion:
    "Mark this game as cancelled? Players don't get a message. You can change it back on this page.",
  didntHappenConfirm: "Yes, mark it as cancelled",
  didntHappenFailed: "Couldn't mark the game as cancelled",
  didntHappenChanged: "This game has changed since you opened it. Reload the page.",
  markedCancelled: "The game is marked as cancelled.",
  // The two tabs under Manage, Campaigns.
  campaignsTab: "Campaign list",
  attendanceTab: (n: number) => (n > 0 ? `Attendance to mark (${n})` : "Attendance to mark"),
  nothingToMark: "Every game that's over has its attendance marked.",
};

export const REGULARS = {
  pair: "For regulars, fill in both numbers or leave both empty.",
  range: (max: number) => `The numbers for regulars must be whole numbers from 1 to ${max}.`,
  order: "For regulars, the first number can't be higher than the second.",
  who: "Regulars can sign up from the priority time. If nobody qualifies yet, everyone can.",
};

// A campaign's own list of regulars.
export const DB_REGULARS_LIST: Record<string, string> = {
  NOT_ALLOWED: "Only this campaign's DMs and admins can change its regulars.",
  CAMPAIGN_NOT_FOUND: "That campaign no longer exists.",
  REGULAR_NOT_AVAILABLE: "That player can't be added. Reload the page to see who can.",
  REGULAR_END_PAST: "The last day can't be in the past.",
  REGULAR_NOT_LISTED: "That player is no longer on the list. Reload the page.",
};

export const REGULARS_LIST = {
  signedOut: "You're signed out. Sign in again.",
  nobody: "Nobody is listed, so attendance decides who is a regular.",
  allEnded: "Everyone's last day has passed, so attendance decides who is a regular.",
  inForce: "Only the players listed here are regulars. Attendance isn't used.",
  noCharacter: "no character here yet",
  ended: "ended",
  nobodyLeft: "There's nobody else to add.",
  pickPlayer: "Pick a player.",
  badDate: "That isn't a valid date.",
  added: "Regular added.",
  addFailed: "Couldn't add the regular",
  dateSaved: "Last day saved.",
  dateFailed: "Couldn't save the last day",
  removed: "Regular removed.",
  removeFailed: "Couldn't remove the regular",
  removeQuestion: (name: string) => `Remove ${name} from this campaign's regulars?`,
};

// ---- DM/admin pages: recaps ------------------------------------------------------

export const RECAP = {
  tooLong: (max: number) => `The recap can be at most ${max} characters.`,
  notStarted: "You can write the recap once the session has started.",
  cancelled: "This session was cancelled, so it has no recap.",
  saveFailed: "Couldn't save the recap",
  saved: "Recap saved.",
  cleared: "Recap removed.",
  changed:
    "The recap was changed after you opened this page, so nothing was saved. Copy your text first, " +
    "then reload the page: that shows the current recap and clears what you typed here.",
};

// ---- DM/admin pages: bans and character blocks ------------------------------------

// ban_player(), preview_ban(), lift_ban()
export const DB_BANS: Record<string, string> = {
  NOT_LOGGED_IN: "You're signed out. Sign in again.",
  NOT_ALLOWED: "You can only ban players from campaigns you run.",
  BAN_INVALID: "Pick what the player is banned from.",
  CANNOT_BAN_SELF: "You can't ban yourself.",
  PLAYER_NOT_FOUND: "That player no longer exists. Reload the page.",
  ALREADY_BANNED: "That player already has this ban.",
  REASON_TOO_LONG: "The reason can be at most 500 characters.",
  BAN_NOT_FOUND: "That ban was already lifted. Reload the page.",
};

// set_character_dm_block(), preview_character_block()
export const DB_BLOCK: Record<string, string> = {
  NOT_ALLOWED: "You can only block characters in campaigns you run.",
  CHARACTER_NOT_FOUND: "That character no longer exists. Reload the page.",
  CHARACTER_MOVED: "That character has just moved to a campaign you don't run, so nothing changed. Reload the page.",
};

export const BANS = {
  signedOut: "You're signed out. Sign in again.",
  unavailable: "Bans aren't available on this site yet.",
  reasonMax: 500,
  everywhere: "Everywhere",
  allMine: "All campaigns I run",
  allOf: (dm: string | null) => (dm ? `All campaigns ${dm} runs` : "All of a DM's campaigns"),
  noBans: "Nobody is banned.",
  noBlocks: "No characters are blocked.",
  nobodyToBan: "Nobody has signed up or added a character in your campaigns yet.",
  nothingToBlock: "There are no characters to block in your campaigns.",
  reasonOwn: "Only you and admins see this.",
  reasonGlobal: "Only admins see this.",
  pickPlayer: "Pick a player.",
  pickCoverage: "Pick what the player is banned from.",
  pickCharacter: "Pick a character.",
  confirmBan: (name: string, where: string) => `Ban ${name}? Banned from: ${where}.`,
  confirmBlock: (name: string) => `Block ${name}?`,
  losesPlaces: "They lose their place in these games and get a Discord message about it:",
  losesNothing: "They have no upcoming games to lose.",
  confirmLift: (name: string) => `Lift this ban on ${name}? They don't get back places they lost.`,
  confirmUnblock: (name: string) => `Unblock ${name}? The character doesn't get back places it lost.`,
  banned: (name: string, places: number) =>
    places === 0
      ? `${name} is banned.`
      : `${name} is banned and lost ${places === 1 ? "1 place" : `${places} places`} in upcoming games.`,
  blocked: (name: string) => `${name} is blocked.`,
  previewFailed: "Couldn't check their upcoming games",
  banFailed: "Couldn't ban the player",
  liftFailed: "Couldn't lift the ban",
  blockFailed: "Couldn't block the character",
  unblockFailed: "Couldn't unblock the character",
};

// ---- DM/admin pages: roles and co-DMs -------------------------------------------

export const DB_ROLES: Record<string, string> = {
  NOT_ALLOWED: "Only admins can change roles.",
  LAST_ADMIN: "You can't remove the last admin. Make someone else an admin first.",
  PROFILE_NOT_FOUND: "That person no longer exists. Reload the page.",
  ROLE_HAS_SESSIONS: "They still have published games to run. Reload the page and try again to see which.",
};

export const DB_CO_DM: Record<string, string> = {
  NOT_ALLOWED: "Only this campaign's DMs and admins can change its DMs.",
  DM_NOT_ELIGIBLE: "Only people with the DM role can be added. Ask an admin to give them the role.",
  LAST_DM: "You can't remove the campaign's last DM. Add another DM first, or ask an admin.",
  LAST_DM_SESSIONS:
    "This is the campaign's last DM, and it has upcoming published sessions nobody else would run. Add " +
    "another DM first, or name a DM on each of those sessions.",
  CAMPAIGN_NOT_FOUND: "That campaign no longer exists.",
};

export const ROLES = {
  signedOut: "You're signed out. Sign in again.",
  pickRole: "Pick a role.",
  missing: "Missing person.",
  saveFailed: "Couldn't change the role",
  // Published games in the way of making them a player, and what to do about each.
  blocked: (name: string) =>
    `${name} still has published games to run, so they can't become a player yet. For each game below, ` +
    "do what it says or cancel the game, then try again:",
  blockedNamed: "pick another DM for this session",
  blockedOnlyDm: "add another DM to the campaign, or name one on this session",
  draftsNote: "Their name also comes off any drafts they were going to run. The drafts stay.",
  saved: (name: string, role: string) => `${name} is now ${role === "admin" ? "an admin" : role === "dm" ? "a DM" : "a player"}.`,
};

export const CO_DM = {
  pickDm: "Pick a DM to add.",
  addFailed: "Couldn't add the DM",
  removeFailed: "Couldn't remove the DM",
  added: "DM added.",
  removed: "DM removed.",
  removeQuestion: (label: string) =>
    `Remove ${label} as a DM of this campaign? Their name comes off its upcoming sessions. They can still ` +
    "read the past sessions they ran, with the players' notes, but not change anything.",
  // Someone set back to player has no DM powers here any more.
  staffName: (name: string | null, role: string) =>
    name === null ? "Someone who no longer has the DM role" : role === "player" ? `${name} (player)` : name,
};

export const DB_HAND_OVER: Record<string, string> = {
  NOT_ALLOWED: "Only admins can hand over a campaign.",
  CAMPAIGN_NOT_FOUND: "That campaign no longer exists.",
  SAME_DM: "Pick two different people.",
  NOT_A_CAMPAIGN_DM: "The person handing over isn't one of this campaign's DMs any more. Reload the page.",
  DM_NOT_ELIGIBLE: "The new DM needs the DM role first. Change it on the Users tab.",
};

export const HAND_OVER = {
  hint:
    "Replaces a DM of this campaign, also on their sessions here that haven't started. " +
    "Only people with the DM role can take over.",
  pickFrom: "Pick the DM who's handing over.",
  pickTo: "Pick the new DM.",
  confirm: (from: string, to: string) => `Hand over from ${from} to ${to}?`,
  leaves: (from: string) => `${from} will no longer be a DM of this campaign. They can still read the past sessions they ran, but not change them.`,
  moves: (to: string) => `${to} becomes the DM of these sessions:`,
  movesNone: (from: string) => `${from} has no upcoming sessions here to pass on.`,
  statusNote: { draft: "draft", cancelled: "cancelled" } as Record<string, string>,
  place: (to: string, place: string) =>
    place === "waitlist" ? `${to} is on its waitlist as a player` : `${to} has a seat in it as a player`,
  keepsPlace: "Their place as a player stays until they cancel it.",
  previewFailed: "Couldn't check the sessions",
  failed: "Couldn't hand over the campaign",
  done: (to: string, sessions: number) =>
    `${to} has taken over` +
    (sessions === 0 ? "." : `, including ${sessions === 1 ? "1 session" : `${sessions} sessions`}.`),
};

// ---- Admin: archiving people -----------------------------------------------------

export const DB_ARCHIVE: Record<string, string> = {
  NOT_ALLOWED: "Only admins can archive people.",
  PLAYER_NOT_FOUND: "That person no longer exists. Reload the page.",
  NOT_A_PLAYER: "Change their role to player first, then archive them.",
  ALREADY_ARCHIVED: "They're already archived. Reload the page.",
  STILL_A_DM: "They still have games to run. Reload the page and try again to see which.",
  NOT_ARCHIVED: "They're not archived any more. Reload the page.",
};

export const ARCHIVE = {
  hint: "To archive a DM or admin, change their role to player first.",
  nobody: "Nobody is archived.",
  unavailable: "Archiving isn't available on this site yet.",
  since: (date: string) => `archived ${date}`,
  blocked: (name: string) => `${name} still has games to run. Find another DM for these first:`,
  noOtherDm: "has no other DM",
  confirm: (name: string) => `Archive ${name}?`,
  losesPlaces: "They lose their place in these games and get a Discord message about it:",
  losesNothing: "They have no upcoming games to lose.",
  noMessages: (losesPlaces: boolean) =>
    `${losesPlaces ? "After that, they" : "They"} get no Discord messages until they're back.`,
  previewFailed: "Couldn't check their games",
  archiveFailed: "Couldn't archive them",
  restoreFailed: "Couldn't restore them",
};

// ---- Admin: venues and tables ---------------------------------------------------

export const VENUES = {
  notAdmin: "Only admins can change venues and tables.",
  alreadyDeleted: "It was already deleted.",
  goneMeanwhile: "Someone deleted it in the meantime, so there's nothing to save.",
  missingVenue: "Missing venue.",
  missingTable: "Missing table.",
  nameRequired: "Enter a name.",
  nameTooLong: (max: number) => `The name can be at most ${max} characters.`,
  addressTooLong: (max: number) => `The address can be at most ${max} characters.`,
  pickTimezone: "Pick a time zone.",
  timezoneLocked:
    "This venue already has sessions, so its time zone can't change: their times would shift. Ask for help if it really moved.",
  sortOrder: "Order must be a whole number from 0 to 999.",
  venueNameTaken: "Another venue already has that name.",
  tableNameTaken: "This venue already has a table with that name.",
  venueInUse: "This venue still has tables or sessions, so it can't be deleted. Delete its unused tables on the Tables tab first.",
  tableInUse: "This table is used by a session or as a campaign's usual table, so it can't be deleted. Rename it instead.",
  saveFailed: "Couldn't save",
  deleteFailed: "Couldn't delete",
  venueAdded: "Venue added. Add its tables on the Tables tab.",
  tableAdded: "Table added.",
  saved: "Saved.",
  deleted: "Deleted.",
};

// ---- Messages: signup notes, for DMs and admins -----------------------------------

export const NOTES = {
  empty: "No messages. When a player adds a note to their signup, it shows up here.",
  emptyArchive: "Nothing archived.",
  unavailable: "Messages aren't available on this site yet.",
  signedOut: "You're signed out. Sign in again.",
  notFound: "You can no longer read this message.",
  saveFailed: "Couldn't move the message",
};

export const DB_NOTES: Record<string, string> = {
  NOTE_NOT_FOUND: NOTES.notFound,
  NOTICE_NOT_FOUND: NOTES.notFound,
};

// ---- DM/admin pages: moving a character -------------------------------------------

export const MOVE = {
  none: "No characters here can move. Once a character has signed up, it stays.",
  pickCharacter: "Pick a character.",
  pickCampaign: "Pick where it goes.",
  hint: "The player gets a Discord message about it.",
  done: "Moved.",
};

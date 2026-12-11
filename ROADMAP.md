# Videro roadmap

Things we want to do and add. The list is in no particular order and will grow.

## Next

These are the next things to work on, in this order.

1. **Graphics as editor elements.** Build as much as possible in the editor from individual elements (text, shapes, images, clips, keyframes) instead of rendering one single overlay with something like HyperFrames, so every piece stays editable on the timeline.
2. **Element templates.** Save these element-based graphics as templates that the agent can fully edit: every element, its text, timing, position and style.
3. **Templates by aspect ratio.** Separate templates into 9:16 and 16:9, and only offer the ones that match the timeline.
4. **Always follow the profile.** The agent follows the active profile at all times, unless the user explicitly says otherwise.
5. **Rough cut button.** A button somewhere in the editor that runs a rough cut in one click. It must be optimised to run fast.
6. **Headless and multiple projects at once.** Run Videro headless, so the agent can edit a project without it open in the editor, and work on several projects at the same time. Today, editing or previewing one video while Claude edits another breaks the editor. Each project must keep its own state, playback and edits without interfering with the others.
7. **Profiles.** Finish the Profiles section in Settings so it holds the right things about how we like to edit videos.
8. **Edit history.** Record the full creation and edit history of every project, so it can later be reviewed by us or by AI and used to train how Videro edits. Log every change as it lands, whether made by hand, in the side chat or by Claude over MCP, with who made it, when, and what it touched (the words, media and time ranges, not just ids). Also log what was asked for (side chat messages, and the request behind each MCP edit), undo and redo, marker notes and resolutions, storyboard accept, revise and new-idea notes, profile changes, and imports, generated media and rendered templates. Store only what changed after a starting snapshot, so any point can be rebuilt, and keep a copy outside the project package so history survives deleting a project. The review process itself comes later.
9. **Templates.** Templates built into the app, such as motion graphics templates, and possibly packs and styles as well.

## Planned

- **Windows version.** Make Videro available on Windows as well as Mac.
- **Storyboard button.** A button that builds the storyboard for you, with the storyboard viewable inside Videro.
- **Personal styles.** Your own editing styles built into Videro, so you can pick one and apply it.
- **Draw on screen while recording.** Draw on the screen during a screen recording and have the drawing captured in the recording.
- **Replace the GitHub links.** The GitHub repo is now private, so the app's Send Feedback menu item, the Report a Problem button and the tour's Documentation link were removed. Give them new homes that don't depend on GitHub.
- **Bug reporting.** Set up a way for people to report bugs from inside Videro, now that GitHub issues aren't public.
- **Templates in the Video Manifest.** Add templates to the Video Manifest.
- **Plain text as text elements.** When something inserted is just text, add it as a Videro text element, not a rendered motion graphic.

## Done

- **Agent edits stay with their project and timeline.** Sessions stay bound when you switch windows or timelines. If the session target becomes unavailable, the agent refuses the edit.
- **Record clicks in screen recordings.** Screen recordings save when and where each click happened, and the agent sees them in inspect_media so it knows where to zoom.
- **Your own templates.** The agent can save, list and rename your own motion templates, and Edit Details… in the Templates tab names them and says when to use them.
- **Any file in the chat.** Drop, paste or attach any file in the side chat. Media is imported; PDFs, Word documents and text files are read and sent to the agent.
- **HTML templates on the timeline.** Add a template to the timeline from the Templates tab or the agent. It becomes its own clip type, rendered in the background to a cached transparent video, with its sound effects placed as linked audio clips. The agent can rewrite a placed template's page to change its text, and the clip renders again.
- **Copy and paste properties.** Right-click Position, Scale, Rotation, Opacity, Crop or text Size in the Properties panel to copy the value and paste it onto other clips.

- **Properties tabs in full screen.** The Timeline tabs and the Video, Adjust and Audio tabs now show and work when the editor is full screen.
- **Claude with a subscription.** The side chat can run through Claude Code on a Claude subscription, with no API key.

This document is relevant to v5 only, Includes debug shots and comparison shots. Scroll down if you only want to see the debug shots.





Comparison shots:



Outdoor, large scale color bleeding from the trees

Off
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_15_30_235" src="https://github.com/user-attachments/assets/9d3385c6-8a79-4080-acdb-c04e3bb463a6" />
On
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_15_29_717" src="https://github.com/user-attachments/assets/ad3ec960-ea6a-4263-bb53-70c30c5ec7de" />


Low light, warm glow from the brazier

Off
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_08_04_248" src="https://github.com/user-attachments/assets/3867f053-bb2c-4fbb-af07-c549d395500b" />
On
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_08_03_706" src="https://github.com/user-attachments/assets/cbef48b0-5878-44e0-9ecb-2b716c1e1322" />


Sunlit patch in a semi enclosed space, showcases emitter aware occlusion and natural light transport

Off
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_03_11_666" src="https://github.com/user-attachments/assets/f3c77f68-586f-4ccb-be1a-e1c2559081ec" />
On
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_03_11_100" src="https://github.com/user-attachments/assets/8f5ea6e6-dd26-4432-b886-510bca94f79a" />


Vegetation and color bleeding shot in Toussaint, showcases how an almost completely indirectly lit scene looks

Off
<img width="2560" height="1440" alt="witcher3_2026_12_30_01_54_06_185" src="https://github.com/user-attachments/assets/6c47f41c-cd8b-43b7-8090-1d957fef196a" />
On
<img width="2560" height="1440" alt="witcher3_2026_12_30_01_54_05_144" src="https://github.com/user-attachments/assets/a6d9816b-7034-4358-867b-a95224fd02c2" />


Busy scene, showcases color bleeding, intact dynamic range, and light transport accuracy

Off
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_06_36_981" src="https://github.com/user-attachments/assets/db0a6d42-3078-4f2e-8024-bd4979642df6" />
On
<img width="2560" height="1440" alt="witcher3_2026_12_30_02_06_36_373" src="https://github.com/user-attachments/assets/9a568b5a-2973-4776-bdfa-a50e233cb603" />






Debug shots from a single scene:

Vanilla lighting:
<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_19_719" src="https://github.com/user-attachments/assets/a1d89d59-59be-4d9a-b5a5-7bbbf523aec5" />


Emitters (bright surfaces, lightsources, etc. Orange means the surface is a lightsource/bright surface)

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_59_06_959" src="https://github.com/user-attachments/assets/b4817424-87f9-464e-9b9e-bed269a79c60" />

Thickness measurment (red means thin/object boundry)

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_59_514" src="https://github.com/user-attachments/assets/373dc705-4aef-4858-a900-331b9f6c7440" />


Cascade visibility (where light has a harder time to reach, not used for occlusion, only attenuates light in harder to reach places, lightly affected by emitters)

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_37_059" src="https://github.com/user-attachments/assets/6fb46dbb-65cb-44b5-b93b-17651f0816c9" />


Cascades 1 to 6, in order, denoised and accumulated:
<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_47_717" src="https://github.com/user-attachments/assets/696e705c-0b55-454f-9ffb-003db2c36b4d" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_51_568" src="https://github.com/user-attachments/assets/17c01bd5-c429-41c0-8766-52a7ded3ae4d" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_55_444" src="https://github.com/user-attachments/assets/50a2fe28-700f-4ff5-95f1-fc144a0e4d26" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_00_981" src="https://github.com/user-attachments/assets/8660e4b4-ec3f-4c48-9614-d48504de8399" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_05_199" src="https://github.com/user-attachments/assets/24ba38aa-3a42-48f4-a267-d1340450d784" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_10_064" src="https://github.com/user-attachments/assets/a341b9d9-d021-4f53-b323-2d169c672929" />


Cascade probes (All, 3rd cascade, 5th cascade, in order. Probes being off-center is due to jitter or anchoring, red means sky early out triggered)

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_20_905" src="https://github.com/user-attachments/assets/016ab916-0ac7-44ce-9ad7-e5b373e8a243" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_28_593" src="https://github.com/user-attachments/assets/82b0e2b5-3bd3-4b5a-a96b-77e1a6588889" />

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_33_160" src="https://github.com/user-attachments/assets/4147cc6a-2c89-40e9-9a0a-635e11e8f38a" />


Occlusion, emitter aware, attenuated more the brighter somewhere is:
<img width="2560" height="1440" alt="witcher3_2027_01_01_17_58_43_863" src="https://github.com/user-attachments/assets/6b21198c-7367-4fb9-ad02-9d9fc3cb5190" />


Offscreen light (offscreen canvas captured light, fancy feature XD)

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_59_29_510" src="https://github.com/user-attachments/assets/70052fea-3056-4ea2-8bc9-18ba2ad581ab" />

Final GI buffer after denoise:

<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_28_475" src="https://github.com/user-attachments/assets/b71f8f1d-aa94-4ee6-a177-51f56a628f9b" />

Final scene with CRCGI:
<img width="2560" height="1440" alt="witcher3_2027_01_01_17_57_19_056" src="https://github.com/user-attachments/assets/e340f989-bfd7-43da-9ff0-72d7b121dcd6" />


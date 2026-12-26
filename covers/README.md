# Capas

Uma subpasta por estilo (ex.: `manga/`, `minimalista/`) com as imagens dentro:

    covers/manga/capa1.jpg
    covers/minimalista/capa2.png

No Kindle, `Ferramentas -> Gaveta -> Atualizar capas` baixa tudo para
`/mnt/us/screenshots/<estilo>/`. Depois escolha a pasta do estilo nas
configuracoes de protetor de tela do KOReader.

- Extensoes aceitas: jpg, jpeg, png.
- Nomes so com letras, numeros, espaco, ponto, hifen e underscore.
- Depois de adicionar ou trocar imagens: `python3 tools/gen_manifest.py`, commit e push.
